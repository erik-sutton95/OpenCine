// PTP-IP protocol/session layer for the Android facade.
//
// Socket-ownership decision: the sockets live HERE, in Swift, inside the facade
// target; not in Kotlin. AGENTS.md says platform adapters own sockets, and on
// Android the facade *is* the platform adapter: routing every PTP-IP packet
// Kotlin↔Swift over JNI would put several JNI round trips on each transaction
// (and per live-view frame later), while the core deliberately exposes a
// transaction-level `CameraTransport` boundary rather than a packet-pump engine.
// This mirrors `ios/Runner/PTPIPTransport.swift` + `NativeCameraSession.swift`
// (the iOS shell's twin of this file) with the same core codecs underneath;
// the Kotlin side sees only coarse connect / read-property / disconnect calls.
// See docs/investigations/android-core-feasibility.md ("Where sockets go").
//
// Everything below is adapter glue over `OpenZCineCore`: packet framing,
// handshake payloads, transaction collection, property decoding, and pairing
// policies all come from the core. This file compiles on Darwin too, so the
// fake-camera tests in `Tests/OpenZCineAndroidFacadeTests` exercise the exact
// bytes-on-the-wire behavior that ships in the Android `.so`.

import Foundation
import OpenCineNikon

import struct OpenCineCameraVocabulary.CaptureCodecColorChoices
import enum OpenCineCameraVocabulary.ControlRefusal
import enum OpenCineCameraVocabulary.RecordBlock

/// PTP-IP initiator identity for Android; deliberately the *same* identity iOS presents.
///
/// Nikon keys a paired-computer profile to the initiator GUID, so sharing it means one
/// camera-side profile serves every OpenZCine install on either platform: pair a body once
/// from any device and the rest connect straight to that profile. Android used to send its
/// own GUID, which made it a stranger to a body paired from an iPhone (`rejectedInitiator`).
public enum AndroidPTPIPInitiator {
    /// Mirrors ``PTPIPInitiator/appGUID``. The Kotlin side sends the same bytes over JNI
    /// (`PtpIpInitiatorIdentity.guid`); this is the default for the facade's own callers.
    public static let appGUID = PTPIPInitiator.appGUID

    /// Mirrors ``PTPIPInitiator/friendlyName`` so a profile looks identical whichever
    /// platform created it.
    public static let friendlyName = PTPIPInitiator.friendlyName
}

#if canImport(Android)
    import Android
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Darwin)
    import Darwin
#endif

#if os(Android)
    /// One-shot stop flag for the USB establishment event pump. Set from the
    /// establish thread, read from the pump thread; hence the lock.
    final class USBEventPumpFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var stop = false
        var stopRequested: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stop
        }
        func requestStop() {
            lock.lock()
            stop = true
            lock.unlock()
        }
    }
#endif

/// Whether the custom Picture Control names need reading again: true for a new session and
/// after a `PictureControlAdjustChanged` event. Set from the event thread, taken by the command
/// thread; hence the lock.
final class PictureControlNamesState: @unchecked Sendable {
    private let lock = NSLock()
    private var stale = true
    func markStale() {
        lock.lock()
        stale = true
        lock.unlock()
    }
    /// Returns whether the names were stale and clears the flag.
    func takeStale() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let was = stale
        stale = false
        return was
    }
}

/// Errors surfaced by the facade's PTP-IP session layer.
public enum PTPIPClientSessionError: Error, LocalizedError, Equatable {
    case connectionFailed(String)
    case connectionClosed
    case timeout(String)
    case unexpectedPacket(expected: String, actual: PTPIPPacketType)
    case initFailed(PTPIPInitFailReason)
    case operationRejected(PTPOperationCode, PTPResponseCode)
    case invalidPacketLength(UInt32)
    case pairingChallengeUnavailable
    /// A saved camera-side profile did not accept this initiator for app control.
    case savedProfileRequired
    /// The dial target is not a numeric IPv4 address (the socket layer opens no host names).
    case nonNumericHost
    case appControlUnavailable
    case unsupportedProperty(UInt32)
    case unsupportedControl(PTPCameraControl, String)
    case unsupportedAndroidControl(String, String)
    case controlReadbackMismatch(String, String)
    case invalidPropertyDescriptor(UInt32)
    case unwritablePropertyDescriptor(UInt32)
    case liveViewAlreadyActive
    case mediaModeActive
    case mediaModeRequired
    case focusStateUnavailable
    case eventDrainAlreadyActive
    /// OpenSession answered Access_Denied: the body is recording and opens no session until the
    /// take ends (Nikon MTP spec (ZR), section 6.2; iOS `NativeCameraSessionError.cameraRecording`).
    case cameraRecording

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let message):
            return message
        case .connectionClosed:
            return "The camera closed the connection."
        case .timeout(let label):
            return "\(label) timed out."
        case .unexpectedPacket(let expected, let actual):
            return "Expected \(expected), got PTP-IP packet \(actual.rawValue)."
        case .initFailed(.busy):
            return
                "Another device is connected to this camera. Disconnect it there, then try again."
        case .initFailed(let reason):
            return "The camera rejected the PTP-IP handshake: \(reason)."
        case .operationRejected(let operation, let response):
            return "Camera rejected \(operation) with response \(response)."
        case .invalidPacketLength(let length):
            return "Invalid PTP-IP packet length \(length)."
        case .pairingChallengeUnavailable:
            return
                "The camera did not provide a pairing code. Restart Connect to Smart Device on the camera, then pair again."
        case .nonNumericHost:
            return "Enter a numeric IPv4 camera address. Host names are not supported yet."
        case .savedProfileRequired:
            return "The camera requires first-time pairing before app control can start."
        case .cameraRecording:
            return "The camera is recording. It reconnects when the take ends."
        case .appControlUnavailable:
            return "The camera did not open app-control mode after pairing."
        case .unsupportedProperty(let code):
            return "Property 0x\(PTPIPClientSession.hexString(code)) is not known to the core."
        case .unsupportedControl(let control, let label):
            return "\(String(describing: control)) does not support the selection \"\(label)\"."
        case .unsupportedAndroidControl(let control, let label):
            return "\(control) is not advertised with the selection \"\(label)\" on this camera."
        case .controlReadbackMismatch(let control, let label):
            return
                "The camera accepted \(control) \(label), but its readback did not change. Check the active camera mode and try again."
        case .invalidPropertyDescriptor(let code):
            return
                "Property 0x\(PTPIPClientSession.hexString(code)) returned an invalid descriptor."
        case .unwritablePropertyDescriptor(let code):
            return
                "Property 0x\(PTPIPClientSession.hexString(code)) did not advertise a writable value domain."
        case .liveViewAlreadyActive:
            return "Live view is already streaming on this session."
        case .mediaModeActive:
            return "Live view is unavailable while camera media is open."
        case .mediaModeRequired:
            return "Open camera media before starting an object transfer."
        case .focusStateUnavailable:
            return "Camera focus metadata is not available yet."
        case .eventDrainAlreadyActive:
            return "The camera event channel is already being drained."
        }
    }
}

/// Camera identity assembled from the Init handshake plus `GetDeviceInfo`.
public struct PTPIPClientIdentity: Equatable, Sendable {
    public let cameraName: String
    public let manufacturer: String
    public let model: String
    public let deviceVersion: String
    public let serialNumber: String

    /// Operator-facing camera title, resolved by the core's shared naming policy.
    public var displayName: String {
        CameraDisplayNamePolicy.displayName(
            cameraName: cameraName,
            manufacturer: manufacturer,
            model: model
        )
    }
}

private struct AndroidRawControlMode<Value: FixedWidthInteger & Sendable>: Sendable {
    let label: String
    let raw: Value
}

private enum AndroidWritableDescriptorForm: Sendable {
    case enumeration([[UInt8]])
    case range(minimum: [UInt8], maximum: [UInt8], step: [UInt8])
}

/// Nikon ZR controls whose settable domain is stable even when the body omits or temporarily
/// narrows a descriptor. These are never applied to a different camera model.
private enum AndroidNikonZRControlFallback {
    static let baseISO: [AndroidRawControlMode<UInt8>] = [
        AndroidRawControlMode(label: "Low", raw: 1),
        AndroidRawControlMode(label: "High", raw: 2),
    ]
    /// Nikon K [Choose color temperature] discrete steps (2500–10000 K).
    /// Keep in lockstep with `WhiteBalanceKelvinPolicy.kelvinSteps`.
    static let whiteBalanceKelvin: [AndroidRawControlMode<UInt16>] =
        WhiteBalanceKelvinPolicy.kelvinSteps.map {
            AndroidRawControlMode(label: "\($0)K", raw: UInt16($0))
        }
    static let whiteBalanceModes: [AndroidRawControlMode<UInt16>] = [
        AndroidRawControlMode(label: "Auto", raw: 0x0002),
        AndroidRawControlMode(label: "Natural auto", raw: 0x8016),
        AndroidRawControlMode(label: "Sunny", raw: 0x0004),
        AndroidRawControlMode(label: "Cloudy", raw: 0x8010),
        AndroidRawControlMode(label: "Shade", raw: 0x8011),
        AndroidRawControlMode(label: "Incandescent", raw: 0x0006),
        AndroidRawControlMode(label: "Fluorescent", raw: 0x0005),
        AndroidRawControlMode(label: "Flash", raw: 0x0007),
        AndroidRawControlMode(label: "Preset", raw: 0x8013),
        AndroidRawControlMode(label: "Color temp", raw: 0x8012),
    ]
    static let focusModes: [AndroidRawControlMode<UInt8>] = [
        AndroidRawControlMode(label: "AF-S", raw: 0),
        AndroidRawControlMode(label: "AF-C", raw: 1),
        AndroidRawControlMode(label: "AF-F", raw: 2),
        AndroidRawControlMode(label: "MF", raw: 4),
    ]
    static let focusAreas: [AndroidRawControlMode<UInt16>] = [
        AndroidRawControlMode(label: "Single", raw: 0x8010),
        AndroidRawControlMode(label: "Wide-S", raw: 0x8018),
        AndroidRawControlMode(label: "Wide-L", raw: 0x8019),
        AndroidRawControlMode(label: "Auto", raw: 0x8011),
        AndroidRawControlMode(label: "Subject tracking", raw: 0x8033),
    ]
    static let focusSubjects: [AndroidRawControlMode<UInt8>] = [
        AndroidRawControlMode(label: "Auto", raw: 1),
        AndroidRawControlMode(label: "People", raw: 2),
        AndroidRawControlMode(label: "Animal", raw: 3),
        AndroidRawControlMode(label: "Bird", raw: 5),
        AndroidRawControlMode(label: "Vehicle", raw: 4),
        AndroidRawControlMode(label: "Airplane", raw: 6),
    ]
    static let audioSensitivities: [AndroidRawControlMode<UInt8>] =
        [AndroidRawControlMode(label: "Auto", raw: 0xFF)]
        + (1...20).map { AndroidRawControlMode(label: String($0), raw: UInt8($0)) }
    static let audioInputs: [AndroidRawControlMode<UInt8>] = [
        AndroidRawControlMode(label: "Microphone", raw: 1),
        AndroidRawControlMode(label: "Line", raw: 2),
    ]
    static let onOff: [AndroidRawControlMode<UInt8>] = [
        AndroidRawControlMode(label: "OFF", raw: 0),
        AndroidRawControlMode(label: "ON", raw: 1),
    ]
    static let vibrationReduction: [AndroidRawControlMode<UInt8>] = [
        AndroidRawControlMode(label: "OFF", raw: 0),
        AndroidRawControlMode(label: "ON", raw: 1),
        AndroidRawControlMode(label: "SPORT", raw: 2),
    ]

    // MovScreenSize has NO write fallbacks. Invented packs reboot real ZRs; only the body's
    // DevicePropDesc enum entries may become write targets (see refreshAndroidScreenSizeDescriptor).

    /// Proven Nikon ZR `MovFileType` (0xD0AF) packed values from the Flutter lab capture.
    static let fileTypes: [PTPCameraFileTypeMode] = PTPCameraPropertyDecoders.fileTypeModes(
        fromEnum: [
            0x0000_0801,  // H.264
            0x0001_0800,  // H.265
            0x0001_0A00,  // H.265 10-bit
            0x0010_0A00,  // ProRes 422 HQ
            0x0011_0C00,  // ProRes RAW HQ
            0x0031_0C03,  // R3D NE 12-bit R3D
            0x0002_0C02,  // N-RAW
        ])
}

/// Exact camera-advertised values retained inside the Swift session.
/// What a body's movie ISO list depends on (OpenCine #433).
private struct AndroidISODomain: Equatable {
    let fileType: String?
    let baseISO: String?
    let tones: [PTPPropertyCode: NikonMovieTone]
}

private struct AndroidRawControlCatalog: Sendable {
    var isComplete = false
    var screenSizes: [PTPCameraScreenSizeMode] = []
    var fileTypes: [PTPCameraFileTypeMode] = []
    var apertures: [AndroidRawControlMode<UInt16>] = []
    var whiteBalanceKelvin: [AndroidRawControlMode<UInt16>] = []
    var whiteBalanceModes: [AndroidRawControlMode<UInt16>] = []
    var focusModes: [AndroidRawControlMode<UInt8>] = []
    var focusAreas: [AndroidRawControlMode<UInt16>] = []
    var focusSubjects: [AndroidRawControlMode<UInt8>] = []
    var audioSensitivities: [AndroidRawControlMode<UInt8>] = []
    var audioInputs: [AndroidRawControlMode<UInt8>] = []
    var windFilters: [AndroidRawControlMode<UInt8>] = []
    var attenuators: [AndroidRawControlMode<UInt8>] = []
    var audio32BitFloat: [AndroidRawControlMode<UInt8>] = []
    var movieRecordSlots: [AndroidRawControlMode<UInt8>] = []
    var shutterAngles: [AndroidRawControlMode<UInt32>] = []
    var shutterSpeeds: [AndroidRawControlMode<UInt32>] = []
    var baseISO: [AndroidRawControlMode<UInt8>] = []
    var shutterModes: [AndroidRawControlMode<UInt8>] = []
    var shutterLocks: [AndroidRawControlMode<UInt8>] = []
    var whiteBalanceTints: [(label: String, amberBlue: Int, greenMagenta: Int)] = []
    var vibrationReduction: [AndroidRawControlMode<UInt8>] = []
    var electronicVR: [AndroidRawControlMode<UInt8>] = []
    /// Hi-Res Zoom Off / On from the body's descriptor; empty on bodies without it.
    var hiResZoom: [AndroidRawControlMode<UInt8>] = []
    var stabilizationDescriptors: [PTPPropertyCode: NikonDescriptorEvidence] = [:]
    var allowsApertureFallback = false
    var apertureDescriptorProperty: PTPPropertyCode?
    // Photo-mode descriptor domains (iOS `cameraControlOptions` stills equivalents).
    var stillShutterSpeeds: [AndroidRawControlMode<UInt32>] = []
    var stillWhiteBalanceModes: [AndroidRawControlMode<UInt16>] = []
    var imageSizes: [String] = []
    // Photo-mode FUNCTION picker domains. Empty until the body advertises them; the shells then
    // keep a conservative fallback rather than an invented union of the whole Z lineup (#274).
    var exposureModes: [AndroidRawControlMode<UInt16>] = []
    var userModePrograms: [AndroidRawControlMode<UInt8>] = []
    var driveModes: [AndroidRawControlMode<UInt16>] = []
    var meteringModes: [AndroidRawControlMode<UInt16>] = []
    var pictureControls: [AndroidRawControlMode<UInt16>] = []
    /// Movie tones each per-codec tone property offers (`NikonMovieToneCapability`).
    var movieTones: [PTPPropertyCode: [NikonMovieTone]] = [:]
    var rawCompressions: [AndroidRawControlMode<UInt8>] = []
    /// Focus Punch ladder from the `LiveViewZoomArea` descriptor (`NikonFocusPunch.ladder`).
    var focusPunchSteps: [NikonFocusPunchStep] = []
    /// EV labels each side lists (`NikonExposureCompensation`), kept across a side that rejects
    /// its describe so the last read list survives a photo/video switch.
    var exposureCompensations: [String] = []
    var stillExposureCompensations: [String] = []
    /// ISO values the body lists, low to high, keyed by the property that lists them: the movie
    /// codec's (`ISOPickerPolicy.descriptorProperty`) and the photo ExposureIndexEx (OpenCine #433).
    var isos: [PTPPropertyCode: [String]] = [:]

    func capabilities(
        properties: PTPCameraPropertySnapshot,
        whiteBalanceTint: String?,
        isScreenSizeReadbackCurrent: Bool,
        usesNikonZRFallbacks: Bool
    ) -> AndroidCameraControlCapabilities {
        guard isComplete else {
            return AndroidCameraControlCapabilities(
                vibrationReductionDescriptor: stabilizationDescriptors[.movieVibrationReduction]
                    ?? .init(),
                electronicVRDescriptor: stabilizationDescriptors[.electronicVR] ?? .init())
        }
        // Descriptor-recognized short codec only; crop labels and e-VR gating stay fail-closed
        // for unknown file types. ISO may also use the live readback short label when the enum
        // domain has not listed the active codec yet.
        let recognizedCodec = recognizedCurrentCodec(properties.fileType)
        let isoCodec =
            recognizedCodec ?? properties.fileType.map(MonitorTextFormat.codecShortLabel)
        let showsDualBaseCircuits = isoCodec.map(ISOPickerPolicy.showsDualBaseCircuits) ?? false
        let currentScreenSizeLabel: String?
        if isScreenSizeReadbackCurrent,
            let rawScreenSize = properties.rawScreenSize,
            let mode = screenSizeModeMatching(raw: rawScreenSize)
        {
            currentScreenSizeLabel = screenSizeLabel(
                for: mode,
                currentCodec: recognizedCodec,
                usesNikonZRFallbacks: usesNikonZRFallbacks)
        } else {
            currentScreenSizeLabel = nil
        }
        let resolutionFrameRate: String?
        if !isScreenSizeReadbackCurrent {
            // The codec has changed but its D0A0 value has not been read back yet. Do not present
            // the previous codec's resolution as the active selection while the picker uses the
            // new descriptor domain.
            resolutionFrameRate = nil
        } else if let currentScreenSizeLabel {
            resolutionFrameRate = currentScreenSizeLabel
        } else if let raw = properties.rawScreenSize {
            // Camera is the source of truth: always surface the live packing even when it is not
            // (yet) in the enum list. Label from the raw bytes so body-side dial changes appear
            // immediately; write path still only uses camera-advertised catalog packs (iOS).
            let base = PTPCameraPropertyDecoders.screenSize(raw).modeLabel
            resolutionFrameRate = NikonZRRawCropPresentation.label(
                baseLabel: base,
                rawScreenSize: raw,
                currentCodec: recognizedCodec ?? properties.fileType,
                isNikonZR: usesNikonZRFallbacks)
        } else {
            resolutionFrameRate =
                MonitorTextFormat.resolutionLabel(
                    fromProperty: properties.resolution,
                    frameRate: properties.fps ?? 0,
                    fallback: ""
                ).nilIfEmpty
        }
        let photography = StillCapturePolicy.prefersPhotographyChrome(
            selector: properties.captureSelector)
        let activeShutterValues: [String]
        if photography {
            // Photo: the body enumerates the stills speeds valid for the active
            // program/flash state (iOS `optionProperty` for `.stillShutter`);
            // the shell keeps its ladder fallback when empty.
            activeShutterValues = stillShutterSpeeds.map(\.label)
        } else {
            switch properties.shutterMode {
            case .angle: activeShutterValues = shutterAngles.map(\.label)
            case .speed: activeShutterValues = shutterSpeeds.map(\.label)
            // No `MovieShutterMode` (non-ZR bodies): the encoder writes by label shape.
            case nil: activeShutterValues = (shutterAngles + shutterSpeeds).map(\.label)
            }
        }
        let irisValues: [String]
        if !apertures.isEmpty {
            irisValues = apertures.map(\.label)
        } else if usesNikonZRFallbacks, allowsApertureFallback {
            // Empty/omitted f-number enum on ZR; shared-core + lens ladder is safe.
            // A read-only/unwritable descriptor leaves allowsApertureFallback false so
            // we fail closed rather than inventing writes the body will reject.
            irisValues = PTPCameraPropertyDecoders.availableApertures(forLens: properties.lens)
        } else {
            irisValues = []
        }
        // The body's own ISO list for the codec, on any body (OpenCine #433); a ZR without one
        // keeps its ladders and other bodies fail closed.
        let isoDescriptor = isos[ISOPickerPolicy.descriptorProperty(codec: isoCodec ?? "")]
            .flatMap { $0.isEmpty ? nil : $0 }
        let isoValues: [String]
        if usesNikonZRFallbacks, let isoCodec, showsDualBaseCircuits {
            // The body lists only its active circuit; a list from before a base switch falls
            // back to that circuit's ladder.
            switch properties.baseISO {
            case "Low":
                isoValues = ISOPickerPolicy.options(
                    codec: isoCodec, modeIndex: 0, advertised: isoDescriptor)
            case "High":
                isoValues = ISOPickerPolicy.options(
                    codec: isoCodec, modeIndex: 1, advertised: isoDescriptor)
            default:
                // Base circuit has not landed yet; keep the dual-base drum writable
                // with the full union so ISO is never padlock-grayed for a late D0xx.
                isoValues = ISOPickerPolicy.unifiedOptions
            }
        } else if isoCodec != nil, let isoDescriptor {
            isoValues = isoDescriptor
        } else if usesNikonZRFallbacks {
            // Codec or its list not yet known; still expose the ZR ISO ladder.
            isoValues = ISOPickerPolicy.unifiedOptions
        } else {
            isoValues = []
        }
        let whiteBalanceValues: [String]
        if photography {
            // Photo WB: the stills preset enum, with the shared Kelvin dial
            // ladder while the body offers colour-temperature mode (iOS photo
            // WB reuses the movie popup over the stills property).
            whiteBalanceValues =
                (stillWhiteBalanceModes.contains { $0.label == "Color temp" }
                    ? WhiteBalanceKelvinPolicy.kelvinOptions : [])
                + stillWhiteBalanceModes.filter { $0.label != "Color temp" }.map(\.label)
        } else {
            // Same R3D rule as the iOS drum: no automatic WB presets while recording R3D NE.
            whiteBalanceValues = PTPCameraPropertyDecoders.whiteBalanceOptions(
                advertised: (whiteBalanceModes.contains { $0.label == "Color temp" }
                    ? whiteBalanceKelvin.map(\.label) : [])
                    + whiteBalanceModes.filter { $0.label != "Color temp" }.map(\.label),
                codec: properties.fileType)
        }
        return AndroidCameraControlCapabilities(
            resolutionFrameRate: resolutionFrameRate,
            codec: currentCodecOptionLabel(properties.fileType)
                ?? properties.fileType.map(MonitorTextFormat.codecShortLabel),
            whiteBalanceTint: whiteBalanceTint,
            isoValues: isoValues,
            stillIsoValues: isos[.exposureIndexEx] ?? [],
            shutterValues: activeShutterValues,
            irisValues: irisValues,
            whiteBalanceValues: uniqueLabels(whiteBalanceValues),
            focusModes: focusModes.map(\.label),
            focusAreas: focusAreas.map(\.label),
            focusSubjects: focusSubjects.map(\.label),
            audioSensitivities: audioSensitivities.map(\.label),
            audioInputs: audioInputs.map(\.label),
            windFilters: windFilters.map(\.label),
            attenuators: attenuators.map(\.label),
            audio32BitFloat: audio32BitFloat.map(\.label),
            movieRecordSlots: movieRecordSlots.map(\.label),
            baseISO: showsDualBaseCircuits ? baseISO.map(\.label) : [],
            shutterModes: shutterModes.map(\.label),
            shutterLocks: shutterLocks.map(\.label),
            whiteBalanceTints: whiteBalanceTints.map(\.label),
            resolutionFrameRates: screenSizes.map {
                screenSizeLabel(
                    for: $0,
                    currentCodec: recognizedCodec,
                    usesNikonZRFallbacks: usesNikonZRFallbacks)
            },
            codecs: codecRows.map(\.label),
            vibrationReduction: vibrationReduction.map(\.label),
            // Unknown/raw codecs fail closed: only a recognized non-raw codec unlocks e-VR.
            electronicVR:
                recognizedCodec.map(MonitorTextFormat.isRawCodec) == false
                ? electronicVR.map(\.label) : [],
            hiResZoom: hiResZoom.map(\.label),
            imageSizes: imageSizes,
            exposureModes: exposureModes.map(\.label),
            userModePrograms: userModePrograms.map(\.label),
            driveModes: driveModes.map(\.label),
            meteringModes: meteringModes.map(\.label),
            pictureControls: pictureControls.map(\.label),
            rawCompressions: rawCompressions.map(\.label),
            focusPunchSteps: focusPunchSteps.map(\.label),
            exposureCompensations: NikonExposureCompensation.options(
                advertised: exposureCompensations, evStep: properties.exposureEVStep,
                photography: false),
            stillExposureCompensations: NikonExposureCompensation.options(
                advertised: stillExposureCompensations, evStep: properties.exposureEVStep,
                photography: true),
            codecBitDepths: codecBitDepthWireEntries,
            codecBitDepth: currentCodecBitDepthLabel(properties.fileType),
            movieTones: movieToneChoices(properties).colors.map(\.label),
            movieTone: movieToneChoices(properties).selectedColorChoice?.label,
            movieToneEditable: movieToneChoices(properties).colorEditable,
            advertisedIrisValues: apertureDescriptorProperty
                == PTPIPClientSession.apertureDescriptorProperty(
                    captureSelector: properties.captureSelector) ? apertures.map(\.label) : [],
            recordingFormats: screenSizes.map {
                NikonRecordingFormatPresentation(
                    mode: $0, currentCodec: recognizedCodec,
                    isNikonZR: usesNikonZRFallbacks)
            },
            vibrationReductionDescriptor: stabilizationDescriptors[.movieVibrationReduction]
                ?? .init(),
            electronicVRDescriptor: stabilizationDescriptors[.electronicVR] ?? .init()
        )
    }

    /// The one codec and colour popup for the active codec, from the shared Nikon capability.
    func movieToneChoices(_ properties: PTPCameraPropertySnapshot) -> CaptureCodecColorChoices {
        let raw = PTPCameraPropertyDecoders.fileTypeMode(
            forFileType: properties.fileType, in: fileTypes)?.raw
        let offered =
            raw.flatMap(NikonMovieToneCapability.toneProperty(forFileType:)).flatMap {
                movieTones[$0]
            } ?? []
        return NikonMovieToneCapability.codecColorChoices(
            codecs: fileTypes, fileType: raw, offered: offered,
            current: raw.flatMap(properties.movieTone(forFileType:)))
    }

    /// The codec picker's rows, grouped by the shared core so both shells collapse a two-depth
    /// family the same way instead of each deciding in UI code.
    private var codecRows: [PTPCameraCodecFamily] {
        PTPCameraPropertyDecoders.codecFamilies(fileTypes)
    }

    /// The depth choices behind those rows, flattened for the JNI wire as
    /// `row␞caption␞writeValue`. Only depth-choice rows contribute, so the shell can never draw a
    /// button for a depth this body did not advertise.
    private var codecBitDepthWireEntries: [String] {
        codecRows.filter(\.offersBitDepthChoice).flatMap { row in
            row.depths.map { "\(row.label)\u{1E}\($0.bitDepthLabel)\u{1E}\($0.label)" }
        }
    }

    /// Every label a codec write may legitimately name: the picker rows, plus each depth's own
    /// advertised label for a row the core collapsed. Both shapes resolve to exactly one
    /// advertised value in `fileTypeMode(forCodecLabel:currentFileType:)`.
    var codecWriteLabels: [String] {
        codecRows.map(\.label)
            + codecRows.filter(\.offersBitDepthChoice).flatMap { $0.depths.map(\.label) }
    }

    /// The caption of the depth the body is recording at, when its codec row offers a choice.
    private func currentCodecBitDepthLabel(_ codec: String?) -> String? {
        guard
            let row = PTPCameraPropertyDecoders.codecFamily(forFileType: codec, in: codecRows),
            row.offersBitDepthChoice,
            let mode = PTPCameraPropertyDecoders.fileTypeMode(forFileType: codec, in: fileTypes)
        else { return nil }
        return mode.bitDepthLabel
    }

    /// The body's current codec, resolved against the advertised catalog by its exact raw value
    /// and reported as the FAMILY short label ("H.265"); crop presentation and e-VR gating are
    /// family decisions. Matching on the raw matters because a picker label now carries the bit
    /// depth whenever a body advertises more than one variant of a family (#276).
    private func recognizedCurrentCodec(_ codec: String?) -> String? {
        guard
            let mode = PTPCameraPropertyDecoders.fileTypeMode(forFileType: codec, in: fileTypes)
        else { return nil }
        return MonitorTextFormat.codecShortLabel(PTPCameraPropertyDecoders.fileType(mode.raw))
    }

    /// The advertised codec ROW the body is currently on; the picker's selected option. A family
    /// the body offers at two bit depths is one row; the depth rides beside it (`codecBitDepth`)
    /// rather than in the row label. Nil until the descriptor and readback agree, so the drum
    /// never claims a selection the catalog cannot write back.
    private func currentCodecOptionLabel(_ codec: String?) -> String? {
        PTPCameraPropertyDecoders.codecFamily(forFileType: codec, in: codecRows)?.label
    }

    /// Resolves a codec pick to exactly one camera-advertised mode, matching iOS
    /// `NativeAppRoot.codecMode(forPickedLabel:)`. A bit-depth button passes that variant's own
    /// label and matches outright; a drum row passes the row label and resolves through the codec
    /// family, keeping the depth the body is recording at when that family offers it. Nothing here
    /// reads a depth out of a label; that guess is the #276 defect.
    func fileTypeMode(forCodecLabel label: String, currentFileType: String?)
        -> PTPCameraFileTypeMode?
    {
        if let exact = fileTypes.first(where: { $0.label == label }) { return exact }
        guard let row = codecRows.first(where: { $0.label == label }) else { return nil }
        let depth = PTPCameraPropertyDecoders.fileTypeMode(
            forFileType: currentFileType, in: fileTypes)?.bitDepth
        return row.depths.first { $0.bitDepth == depth } ?? row.depths.first
    }

    /// Resolves a picker label to a camera-advertised mode; same matching as iOS
    /// `NativeAppRoot` resolution write: presentation label, bare mode label, then bare
    /// presentation. Writes only the exact descriptor `raw` (never invent packs).
    func screenSizeMode(
        for label: String,
        properties: PTPCameraPropertySnapshot,
        usesNikonZRFallbacks: Bool
    ) -> PTPCameraScreenSizeMode? {
        let currentCodec = recognizedCurrentCodec(properties.fileType)
        // Shared-core ordering, not a first(where:) over OR'd comparisons: the loose clause strips
        // the `[FX]`/`[DX]` tag from both sides, so a picked `[DX]` label used to land on whichever
        // FX mode came first. See `pickedModeIndex`.
        let presentationLabels = screenSizes.map { mode in
            screenSizeLabel(
                for: mode,
                currentCodec: currentCodec,
                usesNikonZRFallbacks: usesNikonZRFallbacks)
        }
        return NikonZRRawCropPresentation.pickedModeIndex(
            for: label,
            presentationLabels: presentationLabels,
            modeLabels: screenSizes.map(\.label)
        )
        .map { screenSizes[$0] }
    }

    /// Matches a packed raw to a catalog mode by exact bytes, then by decoded WxH+fps.
    func screenSizeModeMatching(raw: UInt64) -> PTPCameraScreenSizeMode? {
        if let exact = screenSizes.first(where: { $0.raw == raw }) { return exact }
        let live = PTPCameraPropertyDecoders.screenSize(raw)
        return screenSizes.first {
            let size = PTPCameraPropertyDecoders.screenSize($0.raw)
            return size.width == live.width && size.height == live.height && size.fps == live.fps
        }
    }

    private func screenSizeLabel(
        for mode: PTPCameraScreenSizeMode,
        currentCodec: String?,
        usesNikonZRFallbacks: Bool
    ) -> String {
        NikonZRRawCropPresentation.label(
            for: mode,
            currentCodec: currentCodec,
            isNikonZR: usesNikonZRFallbacks)
    }

    private func uniqueLabels(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}

extension String {
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// One storage readback and the ownership generation that captured it.
struct AndroidMediaBrowsePreparation: Sendable {
    let readback: AndroidCameraPropertyReadback
    let ownershipGeneration: UInt64
}

/// A synchronous PTP-IP camera session: two TCP sockets (command + event) to
/// port 15740, the CIPA DC-005 Init handshake, and the Nikon open/pair/identify
/// sequence; the Android twin of `NativeCameraSession.establish`.
///
/// Blocking by design: JNI entry points arrive on JVM threads (Kotlin drives
/// them from `Dispatchers.IO`), so the Dispatch/async machinery the iOS shell
/// needs has no job here. All transactions are serialized on `transactionLock`.
// SAFETY: `@unchecked Sendable`; `nextTransactionID` and socket I/O are only
// touched inside transactions serialized by `transactionLock`.
public final class PTPIPClientSession: @unchecked Sendable {
    /// Selects how this connection establishes Nikon app-control access.
    ///
    /// An unknown Wi-Fi camera must use ``firstTimePairing`` directly. A
    /// `ChangeApplicationMode` probe can interrupt the camera's Wi-Fi pairing
    /// wizard before `GetPairingInfo` has a chance to provide its challenge.
    public enum ConnectionStrategy: Equatable, Sendable {
        /// Reconnect through a camera-side profile that has already paired this initiator.
        case savedProfile
        /// Establish a new profile without probing app control first.
        case firstTimePairing
        /// Try a saved profile, then pair only if the profile is specifically rejected.
        ///
        /// This is appropriate for USB, where there is no Wi-Fi pairing wizard
        /// to disrupt. It preserves the facade's pre-strategy compatibility behavior.
        case restoreProfileThenPairing
    }

    private let command: PosixTCPSocket?
    private let event: PosixTCPSocket?
    #if os(Android)
        /// USB owns the physical endpoints in Kotlin. Swift owns the generic
        /// PTP containers and every session operation above this transport.
        private let usbTransport: AndroidUSBPTPTransport?
    #endif
    private let transactionLock = NSLock()
    /// Serializes high-level camera-changing command sequences with recording,
    /// media ownership transitions, and teardown. Individual wire transactions
    /// still use `transactionLock`, so live-view frame reads stay safe between
    /// a multi-write control sequence's individual PTP transactions.
    private let commandLifecycleLock = NSLock()
    private let focusRackRuns = NikonFocusRackRunRegistry()
    /// Accumulated Android monitor state. Access only while
    /// `commandLifecycleLock` is held so a refresh cannot race control writes,
    /// media ownership, or teardown.
    /// See the arming site in `executeTransaction`. Internal so the dribbling-camera test can
    /// shrink it; nothing else writes it.
    var commandTransactionDeadlineNanoseconds: UInt64 = 15_000_000_000

    private var androidPropertySnapshot = PTPCameraPropertySnapshot()
    /// The property whose write the camera refused in the last `applyAndroidControl`, so
    /// `controlRefusal(for:)` can tell a dial value or a Control lock from a mode refusal.
    private var lastRefusedControlProperty: UInt32?
    /// Remote mode the operator chose for this session (`holdRemoteMode`).
    private var remoteModeHeld = false
    /// Why the last record start was refused (`lastRecordRefusal`); guarded by the lifecycle lock.
    private var recordRefusal: [RecordBlock] = []
    /// Custom Picture Control names per menu (#455), read once per connection and again after a
    /// `PictureControlAdjustChanged` event.
    private var androidPictureControlNames = NikonPictureControlNames()
    private var androidMoviePictureControlNames = NikonPictureControlNames()
    private let androidPictureControlNamesState = PictureControlNamesState()
    /// A drifted body clock found at bootstrap, waiting for the first poll tick that carries the
    /// shell's authoritative record state. See `CameraClockSync` for the policy and the reason
    /// the write is deferred.
    private var androidClockSyncStaged = false
    /// `false` from a codec transition until `MovScreenSize` (`D0A0`) is read back again. This
    /// prevents a previous codec's active resolution from being rendered as current while its
    /// camera-advertised picker domain is already refreshed.
    private var androidScreenSizeReadbackIsCurrent = false
    private var androidStorageInfo: PTPStorageInfo?
    private var androidStorageSlots: [AndroidCameraStorageSlot] = []
    private var androidControlCatalog = AndroidRawControlCatalog()
    private var androidWhiteBalanceTint: String?
    private var androidPropertyPollIndex = 0
    private var androidEVIndicatorPollTick = 0
    private var androidAutoExposurePollTick = 0
    private var androidLastStorageRefreshAt: Date?
    private var androidLastDescriptorRefreshAt: Date?
    /// Remaining property reads of a photo↔video flip's value burst, drained
    /// in bounded chunks per poll tick so frames keep interleaving.
    private var androidPendingModeFlipBurst: [PTPPropertyCode] = []
    /// A flip marked the descriptor domains stale; the pass runs once after
    /// the value queue drains.
    private var androidDescriptorsDueForModeFlip = false
    /// Storage reads left for a flip's stills card and ActiveSlot alignment;
    /// they run after the value queue drains, even while streaming, until one
    /// completes. Bounded so a body that keeps refusing cannot tax every frame.
    private var androidStorageAttemptsForModeFlip = 0
    private var nextTransactionID: UInt32 = 1
    private var isClosed = false

    /// Latest completed command-channel request/response duration. This has a
    /// dedicated lock because the live-view pump and UI commands may publish
    /// measurements independently of `commandLifecycleLock`.
    private let roundTripLock = NSLock()
    private var latestRoundTripMillisecondsStorage: Double?
    /// Bytes-per-second across frame fetches, under the same lock as the round-trip average.
    private var throughputStorage = LinkThroughputSampler()
    /// The live-view pump's watchdog state, republished every poll and cleared when the pump exits.
    /// Shares `roundTripLock` with the other two link measurements the health score reads: same
    /// reader (one score tick), same writer (the pump, which already takes this leaf lock per frame
    /// in `recordFrameTransfer`).
    private var liveViewStreamHealthStorage: AndroidLiveViewStreamHealth?
    /// `MovieRecProhibitionCondition` as read when live view first ran, and whether that read
    /// happened; under `roundTripLock`, a leaf lock the pump already takes.
    private var movieRecordProhibitionAtLiveView: UInt32?
    private var movieRecordProhibitionRead = false

    /// Live-view pump state, guarded by `liveViewCondition` (never by
    /// `transactionLock`; the pump holds that per transaction, and stop/join
    /// must be able to run while a frame fetch is in flight).
    private let liveViewCondition = NSCondition()
    private var liveViewPumpActive = false
    private var liveViewStopRequested = false
    private var mediaModeActive = false
    private var mediaModeOwnershipGeneration: UInt64 = 0
    /// Preview-only pacing selected by the shared Android live-view policy.
    /// Access while `commandLifecycleLock` is held before start, then copied
    /// into the pump under `liveViewCondition`; this never changes camera
    /// recording settings or the camera's card write cadence.
    private var configuredLiveViewFrameIntervalNanoseconds =
        PTPIPClientSession.liveViewFrameIntervalNanoseconds

    /// Latest camera-authored focus header and its live-frame generation. The
    /// pump updates this independently of `commandLifecycleLock`, allowing a
    /// reset command to wait for 3...15 genuinely new headers while retaining
    /// exclusive ownership of high-level camera-changing work.
    private let focusFrameCondition = NSCondition()
    private var latestLiveViewFocus: PTPLiveViewFocusInfo?
    /// The camera magnifier's window the latest picture shows (Focus Punch), nil while the
    /// picture is the whole frame. Guarded by `focusFrameCondition`, like the focus above.
    private var latestZoomWindow: PTPLiveViewZoomWindow?
    private var focusFrameGeneration: UInt64 = 0

    /// Event-channel ownership. PTP-IP events arrive on their own TCP socket,
    /// so a dedicated reader can drain sparse camera pushes without blocking
    /// serialized command transactions or live-view frame reads.
    private let eventDrainCondition = NSCondition()
    private var eventDrainActive = false
    private var eventDrainStopRequested = false

    /// The socket drain's `onEvent` sink, shared with the `GetEventEx` capture poll so a
    /// body-fired capture reaches Kotlin through the SAME callback path whichever channel
    /// delivered it (mirrors iOS routing both the socket event and the poll through one
    /// handler). Guarded by `deviceEventSinkLock`, which is held for the whole poll delivery so
    /// a concurrent drain teardown cannot release the Kotlin listener mid-callback.
    private let deviceEventSinkLock = NSLock()
    private var deviceEventSink: (@Sendable (PTPEvent) -> Void)?

    /// Media payload pump state. Like live view, this is independent of the
    /// transaction lock so stop/join can proceed while one camera read is in
    /// flight.
    private let mediaTransferCondition = NSCondition()
    private var mediaTransferActive = false
    /// The instant-review baseline (last known object handles per storage)
    /// and the handles `ObjectAdded` announced since. Seeded outside the
    /// shutter path so the release itself never waits on enumeration; noted
    /// from both event channels, so it locks internally.
    let stillReviewTracker = NikonStillReviewObjectTracker()
    /// Aborts an in-flight chunked review fetch so the shared channel is
    /// released the moment the review is dismissed.
    var stillReviewFetchCancelled = false
    private var mediaTransferStopRequested = false

    /// Camera identity resolved during `connect`. Written once by
    /// `identify()` during establishment, before the session escapes to
    /// callers, so reads never race the write.
    public private(set) var identity: PTPIPClientIdentity

    /// Actual DeviceInfo operations, populated only during establishment before publication.
    /// Name-based control fallbacks never authorize extended media reads.
    private var mediaTransferOperations: Set<UInt16> = []

    /// Privacy-safe connect-gate line sink. Set by the JNI connect wrappers so
    /// a Share Diagnostics report can show body family and DeviceInfo outcome.
    var connectTraceSink: ((String) -> Void)?

    /// True only for the production target whose stable descriptor omissions have explicit policy.
    private var usesNikonZRFallbacks: Bool {
        let manufacturer = identity.manufacturer.trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        let model = identity.model.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return manufacturer.contains("NIKON") && (model == "ZR" || model == "NIKON ZR")
    }

    private init(command: PosixTCPSocket, event: PosixTCPSocket, identity: PTPIPClientIdentity) {
        self.command = command
        self.event = event
        #if os(Android)
            usbTransport = nil
        #endif
        self.identity = identity
    }

    #if os(Android)
        private init(usbTransport: AndroidUSBPTPTransport, identity: PTPIPClientIdentity) {
            command = nil
            event = nil
            self.usbTransport = usbTransport
            self.identity = identity
        }
    #endif

    // MARK: - Connect

    /// Connects, handshakes, and establishes an app-control PTP session.
    ///
    /// Use ``ConnectionStrategy/firstTimePairing`` for an unknown Wi-Fi
    /// camera. ``ConnectionStrategy/restoreProfileThenPairing`` remains the
    /// compatibility default for callers that have not yet selected a strategy.
    /// Progress is pushed through `onPhase` (`.handshaking`, `.pairing`,
    /// `.confirmOnCamera` with the PIN as detail after `ConfirmPairing`
    /// succeeds, `.connected`).
    public static func connect(
        host: String,
        port: UInt16 = UInt16(ptpIPPort),
        guid: Data = AndroidPTPIPInitiator.appGUID,
        friendlyName: String = AndroidPTPIPInitiator.friendlyName,
        timeoutMilliseconds: Int32 = 10_000,
        strategy: ConnectionStrategy = .restoreProfileThenPairing,
        onPhase: (CameraConnectionPhase, String) -> Void = { _, _ in },
        onConnectTrace: @escaping (String) -> Void = { _ in }
    ) throws -> PTPIPClientSession {
        try connect(
            host: host, endpoint: Endpoint(port: port), guid: guid, friendlyName: friendlyName,
            timeoutMilliseconds: timeoutMilliseconds, strategy: strategy, onPhase: onPhase,
            onConnectTrace: onConnectTrace)
    }

    /// The two streams come from the same endpoint. A supplied stream is already connected
    /// and transfers descriptor ownership to the session, including on handshake failure.
    struct Endpoint: Sendable {
        let port: UInt16
        var openStream: (@Sendable () throws -> Int32)?
    }

    static func connect(
        host: String,
        endpoint: Endpoint,
        guid: Data = AndroidPTPIPInitiator.appGUID,
        friendlyName: String = AndroidPTPIPInitiator.friendlyName,
        timeoutMilliseconds: Int32 = 10_000,
        strategy: ConnectionStrategy = .restoreProfileThenPairing,
        onPhase: (CameraConnectionPhase, String) -> Void = { _, _ in },
        onConnectTrace: @escaping (String) -> Void = { _ in }
    ) throws -> PTPIPClientSession {
        onPhase(.handshaking, "")
        switch strategy {
        case .savedProfile:
            return try connectSavedProfileSettlingHandoff(
                host: host,
                endpoint: endpoint,
                guid: guid,
                friendlyName: friendlyName,
                timeoutMilliseconds: timeoutMilliseconds,
                onPhase: onPhase,
                onConnectTrace: onConnectTrace
            )
        case .firstTimePairing:
            return try connectFirstTimePairing(
                host: host,
                endpoint: endpoint,
                guid: guid,
                friendlyName: friendlyName,
                timeoutMilliseconds: timeoutMilliseconds,
                onPhase: onPhase,
                onConnectTrace: onConnectTrace
            )
        case .restoreProfileThenPairing:
            do {
                return try connectSavedProfileSettlingHandoff(
                    host: host,
                    endpoint: endpoint,
                    guid: guid,
                    friendlyName: friendlyName,
                    timeoutMilliseconds: timeoutMilliseconds,
                    onPhase: onPhase,
                    onConnectTrace: onConnectTrace
                )
            } catch {
                guard let sessionError = error as? PTPIPClientSessionError,
                    sessionError == .savedProfileRequired
                else {
                    throw error
                }
                return try connectFirstTimePairing(
                    host: host,
                    endpoint: endpoint,
                    guid: guid,
                    friendlyName: friendlyName,
                    timeoutMilliseconds: timeoutMilliseconds,
                    onPhase: onPhase,
                    onConnectTrace: onConnectTrace
                )
            }
        }
    }

    /// "Another initiator holds me." The one case this clears by itself is the handoff: the
    /// other device just disconnected and the body is still tearing its session down. One retry
    /// after a settle long enough for any teardown; never a fast hammer, which lands
    /// mid-teardown and wedges the body's network stack (iOS twin: `establishSession`'s busy
    /// arm). A second busy answer means the other device is genuinely still connected; its
    /// dedicated copy surfaces. Pairing attempts never come through here; a body on its
    /// pairing wizard must not be re-probed.
    private static func connectSavedProfileSettlingHandoff(
        host: String,
        endpoint: Endpoint,
        guid: Data,
        friendlyName: String,
        timeoutMilliseconds: Int32,
        onPhase: (CameraConnectionPhase, String) -> Void,
        onConnectTrace: @escaping (String) -> Void
    ) throws -> PTPIPClientSession {
        do {
            return try connectSavedProfile(
                host: host,
                endpoint: endpoint,
                guid: guid,
                friendlyName: friendlyName,
                timeoutMilliseconds: timeoutMilliseconds,
                onPhase: onPhase,
                onConnectTrace: onConnectTrace
            )
        } catch PTPIPClientSessionError.initFailed(.busy) {
            Thread.sleep(forTimeInterval: 5)
            return try connectSavedProfile(
                host: host,
                endpoint: endpoint,
                guid: guid,
                friendlyName: friendlyName,
                timeoutMilliseconds: timeoutMilliseconds,
                onPhase: onPhase,
                onConnectTrace: onConnectTrace
            )
        }
    }

    private static func connectSavedProfile(
        host: String,
        endpoint: Endpoint,
        guid: Data,
        friendlyName: String,
        timeoutMilliseconds: Int32,
        onPhase: (CameraConnectionPhase, String) -> Void,
        onConnectTrace: @escaping (String) -> Void
    ) throws -> PTPIPClientSession {
        let session = try establishLink(
            host: host,
            endpoint: endpoint,
            guid: guid,
            friendlyName: friendlyName,
            timeoutMilliseconds: timeoutMilliseconds,
            onPhase: onPhase
        )
        session.connectTraceSink = onConnectTrace
        do {
            try establishSavedProfile(on: session, onPhase: onPhase)
            return session
        } catch {
            session.disconnect()
            throw error
        }
    }

    private static func establishSavedProfile(
        on session: PTPIPClientSession,
        onPhase: (CameraConnectionPhase, String) -> Void
    ) throws {
        try session.openSession()
        let policy = session.probeOperationPolicy(requestPairing: false)
        guard try session.enableAppControl(policy: policy) else {
            throw PTPIPClientSessionError.savedProfileRequired
        }
        try session.identify()
        onPhase(.connected, session.identity.displayName)
    }

    #if os(Android)
        /// USB variant of the establish sequence. The cable has no PTP-IP Init
        /// handshake, so there is no pairing step and no paired-GUID trust;
        /// the ZR boots into PC-camera mode and Access_Denies the vendor
        /// app-control switch that Wi-Fi sessions get for free. Monitoring
        /// does not need it, so the path is: open → remote mode → prove live
        /// view streams. [verify-on-HW: ZR over USB-C, 2026-07-17; connects,
        /// streams 24 fps, full metadata.]
        private static func establishUSBSession(
            on session: PTPIPClientSession,
            policy: ZCameraOperationPolicy,
            onPhase: (CameraConnectionPhase, String) -> Void
        ) throws {
            try performingUSBHandshake(.openSession) {
                try session.openSession()
            }
            // Application mode, NOT remote mode, is what keeps the camera
            // BODY awake (remote mode locks it to "Connected to computer").
            // iOS only ever uses application mode. Over USB the ZR's app-mode
            // switch blocks on delivering a StoreRemoved event, so the switch
            // is serviced with a concurrent event pump. The camera has no
            // GetPairingInfo/ConfirmPairing over USB (absent from its USB
            // OperationsSupported), so there is no pairing fallback here.
            // App-control must follow the probed/name-fallback policy: sending
            // ChangeApplicationMode at a gen-1 Z 6 is the USB twin of #292/#348.
            try performingUSBHandshake(.appMode) {
                if try session.enableAppControlServicingEvents(policy: policy) != .ok {
                    // App mode still refused. Degrade to remote mode: the live
                    // feed works, though the camera body stays on "Connected to
                    // computer" (tracked follow-up). Better a working feed than a
                    // failed connect.
                    _ = try? session.executeTransaction(.changeCameraMode, parameters: [1])
                }
            }
            try performingUSBHandshake(.identify) {
                try session.identify()
            }
            onPhase(.connected, session.identity.displayName)
        }

        private static func performingUSBHandshake<Result>(
            _ stage: USBHandshakeStage,
            _ body: () throws -> Result
        ) throws -> Result {
            do {
                return try body()
            } catch let error as USBHandshakeError {
                throw error
            } catch {
                throw USBHandshakeError(stage: stage, underlying: error)
            }
        }
    #endif

    private static func connectFirstTimePairing(
        host: String,
        endpoint: Endpoint,
        guid: Data,
        friendlyName: String,
        timeoutMilliseconds: Int32,
        onPhase: (CameraConnectionPhase, String) -> Void,
        onConnectTrace: @escaping (String) -> Void
    ) throws -> PTPIPClientSession {
        let session = try establishLink(
            host: host,
            endpoint: endpoint,
            guid: guid,
            friendlyName: friendlyName,
            timeoutMilliseconds: timeoutMilliseconds,
            onPhase: onPhase
        )
        session.connectTraceSink = onConnectTrace
        do {
            try establishFirstTimePairing(on: session, onPhase: onPhase)
            return session
        } catch {
            session.disconnect()
            throw error
        }
    }

    private static func establishFirstTimePairing(
        on session: PTPIPClientSession,
        onPhase: (CameraConnectionPhase, String) -> Void
    ) throws {
        try session.openSession()
        let policy = session.probeOperationPolicy(requestPairing: true)
        guard policy.supportsPairing else {
            // No pairing surface on this body (gen 1): joining its access point IS the trust
            // boundary, so first-time connect is just the saved-profile shape. Polling
            // GetPairingInfo here is what put the wireless error on the Z 5's screen (#292).
            guard try session.enableAppControl(policy: policy) else {
                throw PTPIPClientSessionError.savedProfileRequired
            }
            try session.identify()
            onPhase(.connected, session.identity.displayName)
            return
        }
        onPhase(.pairing, "")
        let challenge = try session.waitForPairingChallenge()
        try session.transactExpectingOK(
            .confirmPairing,
            parameters: [PTPIPSessionScript.pairingConfirmValue]
        )
        // `ConfirmPairing` (app-side) has succeeded. The operator must still tap
        // Confirm on the camera body; that restarts the camera AP and this
        // temporary session cannot become a usable monitor session.
        //
        // Do NOT call ChangeApplicationMode / identify here: on real hardware
        // they race the body-confirm reboot, throw (often as a generic
        // unreachable/app-control failure), and Kotlin never reaches the
        // confirm-on-camera wait + saved-profile reconnect (iOS always shuts
        // down after first-time pairing and waits; see
        // `transitionToSavedCameraNetworkCheck`). Publish `confirmOnCamera`
        // then a soft `connected` with the handshake-level name so JNI
        // completes cleanly; the Android shell disconnects and reconnects.
        onPhase(.confirmOnCamera, challenge.pin ?? "")
        onPhase(.connected, session.identity.displayName)
    }

    #if os(Android)
        /// Establishes the same Nikon app-control session over a claimed USB
        /// PTP transport. The platform layer vends raw endpoint bytes only;
        /// generic containers, pairing, identity, and all camera operations
        /// remain in Swift/shared core just like the PTP-IP path.
        static func connectUSB(
            transport: AndroidUSBPTPTransport,
            host: String,
            cameraNameHint: String,
            strategy: ConnectionStrategy = .restoreProfileThenPairing,
            onPhase: (CameraConnectionPhase, String) -> Void = { _, _ in },
            onConnectTrace: @escaping (String) -> Void = { _ in }
        ) throws -> PTPIPClientSession {
            onPhase(.handshaking, "")
            let session = PTPIPClientSession(
                usbTransport: transport,
                identity: PTPIPClientIdentity(
                    cameraName: cameraNameHint,
                    manufacturer: "",
                    model: "",
                    deviceVersion: "",
                    serialNumber: ""
                )
            )
            session.connectTraceSink = onConnectTrace
            // The privacy-safe USB key is a Kotlin-local saved-record lookup;
            // PTP has no network host, so it is neither addressed nor sent here.
            _ = host
            // USB has no Nikon pairing gate: `GetPairingInfo` is a Wi-Fi-only
            // vendor flow, and issuing it on the cable is never answered and
            // wedges the body's USB stack until a replug. Every strategy
            // therefore runs the saved-profile establish here, and an
            // app-control refusal is surfaced as a real error, not routed to
            // pairing.
            _ = strategy
            // A timed-out earlier attempt can leave its response queued on the
            // still-claimed bulk-in pipe, shifting every later read one
            // transaction back. Start each attempt from an empty pipe.
            transport.drainStaleInput()
            do {
                // GetDeviceInfo is the only operation valid outside a session,
                // and every host stack (macOS ICC, Windows, libgphoto2) issues
                // it before OpenSession while enumerating. Observed on the ZR:
                // an OpenSession-first sequence is held unanswered while
                // CloseSession still answers instantly; so match the
                // universal order. Outside a session the TransactionID is 0.
                let probe = try performingUSBHandshake(.deviceInfo) {
                    try transport.executeTransactionSynchronously(
                        operationCode: .getDeviceInfo,
                        transactionID: 0,
                        dataPhase: .dataIn,
                        deadline: .seconds(5)
                    )
                }
                var policy = ZCameraOperationPolicy(operations: [])
                if probe.operationResponse.responseCode == .ok,
                    let info = try? PTPDeviceInfo(data: probe.data)
                {
                    policy = ZCameraOperationPolicy(deviceInfo: info)
                }
                session.mediaTransferOperations = policy.operations
                let probedKnown = policy.isKnown
                policy = policy.resolvingUnknown(cameraName: cameraNameHint)
                session.emitConnectGate(
                    probedKnown: probedKnown,
                    policy: policy,
                    isUSB: true,
                    requestPairing: false
                )
                try establishUSBSession(on: session, policy: policy, onPhase: onPhase)
                return session
            } catch {
                session.disconnect()
                throw error
            }
        }
    #endif

    /// Opens both TCP channels and runs the PTP-IP Init handshake; returns a
    /// session whose identity carries only the handshake camera name so far.
    ///
    /// A first command-channel dial that fails with no route or a connect timeout (a dozing body
    /// whose radio stopped answering ARP) wakes the body once with `NikonBodyWake` and dials once
    /// more. Both the saved-profile and first-time-pairing strategies reach the link through this
    /// one function, so neither can miss the wake. A body that answers goes on to the normal
    /// handshake; one that stays silent ends with the wake's honest asleep-or-off-network copy.
    private static func establishLink(
        host: String,
        endpoint: Endpoint,
        guid: Data,
        friendlyName: String,
        timeoutMilliseconds: Int32,
        onPhase: (CameraConnectionPhase, String) -> Void = { _, _ in }
    ) throws -> PTPIPClientSession {
        // The wait is pushed as `.discovering` with the shared waiting copy, and the retry as
        // `.handshaking`, so Android shows the same waiting step as iOS during the wake.
        var woke = false
        return try NikonBodyWake.dialBlocking(
            host: host,
            isAlive: presenceAlive,
            onWake: {
                woke = true
                report(.waiting, to: onPhase)
            },
            dial: {
                if woke { report(.answered, to: onPhase) }
                return try establishLinkOnce(
                    host: host,
                    endpoint: endpoint,
                    guid: guid,
                    friendlyName: friendlyName,
                    timeoutMilliseconds: timeoutMilliseconds
                )
            }
        )
    }

    /// The phase and detail one wake step pushes to the Kotlin listener. The detail is the shared
    /// waiting copy without a name; the app names the camera from its own saved record.
    static func report(
        _ progress: NikonBodyWake.Progress, to onPhase: (CameraConnectionPhase, String) -> Void
    ) {
        switch progress {
        case .waiting: onPhase(progress.phase, NikonBodyWake.wakingMessage(deviceName: ""))
        case .answered: onPhase(progress.phase, "")
        }
    }

    /// One full PTP-IP dial. Only the command channel's TCP connect is wrapped as a
    /// `DialFailure`: a handshake refusal means the body is up and must never be woken.
    private static func establishLinkOnce(
        host: String,
        endpoint: Endpoint,
        guid: Data,
        friendlyName: String,
        timeoutMilliseconds: Int32
    ) throws -> PTPIPClientSession {
        let command = PosixTCPSocket(
            host: host, port: endpoint.port, label: "command",
            timeoutMilliseconds: timeoutMilliseconds)
        let event = PosixTCPSocket(
            host: host, port: endpoint.port, label: "event",
            timeoutMilliseconds: timeoutMilliseconds)
        do {
            do {
                try command.open(using: endpoint.openStream)
            } catch {
                throw NikonBodyWake.DialFailure(
                    underlying: error,
                    wakeWorthy: isWakeWorthyDial(error: error, errno: command.lastErrno)
                )
            }
            let initRequest = try PTPIPInitCommandRequest(guid: guid, friendlyName: friendlyName)
            try command.send(
                PTPIPPacket(type: .initCommandRequest, payload: Data(initRequest.payloadBytes)))
            let initReply = try command.readPacket()
            if initReply.type == .initFail {
                let fail = try PTPIPInitFail(payloadBytes: Array(initReply.payload))
                throw PTPIPClientSessionError.initFailed(fail.reason)
            }
            guard initReply.type == .initCommandAck else {
                throw PTPIPClientSessionError.unexpectedPacket(
                    expected: "Init_Command_Ack", actual: initReply.type)
            }
            let ack = try PTPIPInitCommandAck(payloadBytes: Array(initReply.payload))

            try event.open(using: endpoint.openStream)
            try event.send(
                PTPIPPacket(
                    type: .initEventRequest,
                    payload: Data(
                        PTPIPInitEventRequest(connectionNumber: ack.connectionNumber).payloadBytes))
            )
            let eventReply = try event.readPacket()
            guard eventReply.type == .initEventAck else {
                throw PTPIPClientSessionError.unexpectedPacket(
                    expected: "Init_Event_Ack", actual: eventReply.type)
            }

            let identity = PTPIPClientIdentity(
                cameraName: ack.cameraName ?? "Nikon camera",
                manufacturer: "", model: "", deviceVersion: "", serialNumber: "")
            return PTPIPClientSession(command: command, event: event, identity: identity)
        } catch {
            command.close()
            event.close()
            throw error
        }
    }

    /// Presence-port liveness on 15741: a connect or a refusal proves the host is up, and the
    /// probe sends zero PTP bytes, so it cannot disturb a body on its pairing wizard.
    private static func presenceAlive(_ host: String) -> Bool {
        let probe = PosixTCPSocket(
            host: host, port: 15_741, label: "liveness", timeoutMilliseconds: 1_500)
        do {
            try probe.open()
            probe.close()
            return true
        } catch {
            let refused = probe.lastErrno == ECONNREFUSED
            probe.close()
            return refused
        }
    }
    /// No route to the body, a host the kernel holds as down after a failed address resolution
    /// (EHOSTDOWN), or the connect deadline; a refusal means the host is up and serving something
    /// else, so waking it cannot change the answer.
    static func isWakeWorthyDial(error: Error, errno: Int32) -> Bool {
        if let sessionError = error as? PTPIPClientSessionError,
            case .timeout = sessionError
        {
            return true
        }
        switch errno {
        case EHOSTUNREACH, EHOSTDOWN, ENETUNREACH, ETIMEDOUT, ETIME: return true
        default: return false
        }
    }

    // MARK: - Session sequence steps

    private func openSession() throws {
        let open = try executeTransaction(.openSession, transactionID: 0, parameters: [1])
        switch NikonOpenSessionAnswer(open.operationResponse) {
        case .opened: return
        case .recording: throw PTPIPClientSessionError.cameraRecording
        case .rejected(let response):
            throw PTPIPClientSessionError.operationRejected(.openSession, response)
        }
    }

    /// DeviceInfo as a gate, before pairing or the app-control switch: both must follow what this
    /// body actually advertises. Sending gen-3 operations at a gen-1 body is not a harmless
    /// rejection; a Z 5 polled with a pairing op it never implemented put a wireless error on its
    /// own screen (#292). Best-effort: a failed fetch yields an unknown policy, which keeps the
    /// modern-surface behaviour on every path. [verify-on-HW: Z 5 over camera AP]
    private func probeOperationPolicy(requestPairing: Bool) -> ZCameraOperationPolicy {
        let probed: ZCameraOperationPolicy
        if let probe = try? executeTransaction(.getDeviceInfo, dataPhase: .dataIn),
            probe.operationResponse.responseCode == .ok,
            let info = try? PTPDeviceInfo(data: probe.data)
        {
            probed = ZCameraOperationPolicy(deviceInfo: info)
        } else {
            probed = ZCameraOperationPolicy(operations: [])
        }
        mediaTransferOperations = probed.operations
        let resolved = probed.resolvingUnknown(cameraName: identity.cameraName)
        emitConnectGate(
            probedKnown: probed.isKnown,
            policy: resolved,
            isUSB: false,
            requestPairing: requestPairing
        )
        return resolved
    }

    fileprivate func emitConnectGate(
        probedKnown: Bool,
        policy: ZCameraOperationPolicy,
        isUSB: Bool,
        requestPairing: Bool
    ) {
        guard
            let line = ConnectAttemptDiagnostic.line(
                event: "connect.gate",
                cameraName: identity.cameraName,
                facts: [
                    "ops": probedKnown ? "known" : "unknown",
                    "fallback": (!probedKnown && policy.isKnown) ? "gen1-name" : "none",
                    "pairing": ConnectAttemptDiagnostic.pairingDecision(
                        policy: policy, isUSB: isUSB, requestPairing: requestPairing),
                    "transport": isUSB ? "usb" : "ptpIP",
                ]
            )
        else { return }
        connectTraceSink?(line)
    }

    /// Nikon app-control gate. `true` when the camera accepted app control;
    /// `false` routes the caller to first-time pairing (core probe policy).
    private func enableAppControl(policy: ZCameraOperationPolicy) throws -> Bool {
        try enableAppControlResponse(policy: policy) == .ok
    }

    /// The app-control switch, by whichever surface this body has: the `ChangeApplicationMode`
    /// operation on gen 2+, a write of 1 to the `ApplicationMode` property (UINT8) on gen 1;
    /// where the operation does not exist and sending it broke the Z 5 connect (#292).
    /// Raw response so the USB path can branch on Access_Denied vs OK.
    func enableAppControlResponse(
        policy: ZCameraOperationPolicy = ZCameraOperationPolicy(operations: [])
    ) throws -> PTPResponseCode {
        if policy.appModeViaOperation {
            return try executeTransaction(.changeApplicationMode, parameters: [1])
                .operationResponse.responseCode
        }
        return try executeTransaction(
            .setDevicePropValue,
            parameters: [PTPPropertyCode.applicationMode.rawValue],
            dataPhase: .dataOut,
            dataOut: Data([1])
        ).operationResponse.responseCode
    }

    #if os(Android)
        /// `ChangeApplicationMode` with the interrupt/event pipe serviced on a
        /// side thread for the duration of the call. Entering application mode
        /// makes the ZR emit a StoreRemoved event, and over USB it stalls the
        /// switch (~5 s, then Access_Denied) until the host drains that event.
        /// ImageCaptureCore on iOS always runs an event loop, so it never
        /// stalls; our establish is single-threaded, so pump events here. The
        /// event endpoint has its own lock; this never blocks the command
        /// pipe carrying the app-mode request itself.
        func enableAppControlServicingEvents(
            policy: ZCameraOperationPolicy = ZCameraOperationPolicy(operations: [])
        ) throws -> PTPResponseCode {
            guard let usbTransport else { return try enableAppControlResponse(policy: policy) }
            let pump = USBEventPumpFlag()
            Thread.detachNewThread {
                while !pump.stopRequested {
                    usbTransport.servicePendingEvent(timeoutMilliseconds: 250)
                }
            }
            defer { pump.requestStop() }
            return try enableAppControlResponse(policy: policy)
        }
    #endif

    /// Polls `GetPairingInfo` until the camera produces a pairing challenge,
    /// with the same cadence as the iOS shell (10 attempts, 250 ms apart).
    private func waitForPairingChallenge() throws -> PTPIPPairingChallenge {
        for _ in 1...10 {
            if let pairInfo = try? executeTransaction(.getPairingInfo, dataPhase: .dataIn),
                PTPIPPairingInfoPolicy.resolve(
                    response: pairInfo.operationResponse.responseCode,
                    byteCount: pairInfo.data.count) == .promptUser
            {
                return PTPIPPairingChallenge(data: pairInfo.data, cameraName: identity.cameraName)
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw PTPIPClientSessionError.pairingChallengeUnavailable
    }

    /// Runs `GetDeviceInfo` and fills in the full identity; in place, so the
    /// session's transaction-ID sequence keeps counting (a fresh instance here
    /// once restarted IDs mid-session, which a real body may reject).
    private func identify() throws {
        let info = try transactExpectingOK(.getDeviceInfo, dataPhase: .dataIn)
        let deviceInfo = try PTPDeviceInfo(data: info.data)
        mediaTransferOperations = deviceInfo.operationsSupported
        identity = PTPIPClientIdentity(
            cameraName: identity.cameraName.isEmpty ? deviceInfo.model : identity.cameraName,
            manufacturer: deviceInfo.manufacturer,
            model: deviceInfo.model,
            deviceVersion: deviceInfo.deviceVersion,
            serialNumber: deviceInfo.serialNumber)
    }

    // MARK: - Properties

    /// Reads one camera property and returns its raw bytes. Mirrors the write path:
    /// standard 16-bit codes use `GetDevicePropValue` (0x1015); the only property ops
    /// gen-1/2 bodies have, and the ones the ZR expects for 2-byte codes; while the
    /// 4-byte extended `0x0001_xxxx` codes use `GetDevicePropValueEx`.
    public func readProperty(_ property: PTPPropertyCode) throws -> Data {
        let operation: PTPOperationCode =
            property.rawValue <= UInt32(UInt16.max)
            ? .getDevicePropValue
            : .getDevicePropValueEx
        return try transactExpectingOK(
            operation, parameters: [property.rawValue], dataPhase: .dataIn
        ).data
    }

    /// Reads one property descriptor with the same width routing as `readProperty`.
    /// Callers decode it only through shared-core descriptor policy.
    private func readPropertyDescriptor(_ property: PTPPropertyCode) throws -> Data {
        let operation: PTPOperationCode =
            property.rawValue <= UInt32(UInt16.max)
            ? .getDevicePropDesc
            : .getDevicePropDescEx
        guard Self.tracksStabilizationDescriptor(property) else {
            return try transactExpectingOK(
                operation, parameters: [property.rawValue], dataPhase: .dataIn
            ).data
        }
        recordStabilizationDescriptor(
            .init(outcome: .pending, operation: operation), property: property)
        do {
            let result = try executeTransaction(
                operation, parameters: [property.rawValue], dataPhase: .dataIn)
            guard result.operationResponse.responseCode == .ok else {
                recordStabilizationDescriptor(
                    .rejected(
                        operation: operation, response: result.operationResponse.rawResponseCode),
                    property: property)
                throw PTPIPClientSessionError.operationRejected(
                    operation, result.operationResponse.responseCode)
            }
            return result.data
        } catch {
            if androidControlCatalog.stabilizationDescriptors[property]?.latestAttempt.outcome
                == .pending
            {
                let busy: Bool
                if let error = error as? PTPIPClientSessionError {
                    busy = error == .mediaModeActive || error == .mediaModeRequired
                } else {
                    busy = false
                }
                recordStabilizationDescriptor(
                    .init(outcome: busy ? .mediaBusy : .transportFailed, operation: operation),
                    property: property)
            }
            throw error
        }
    }

    private static func tracksStabilizationDescriptor(_ property: PTPPropertyCode) -> Bool {
        property == .movieVibrationReduction || property == .electronicVR
    }

    private func recordStabilizationDescriptor(
        _ observation: NikonDescriptorObservation, property: PTPPropertyCode
    ) {
        androidControlCatalog.stabilizationDescriptors[property, default: .init()].record(
            observation)
    }

    private func setStabilizationOptionOrigin(
        _ origin: NikonDescriptorOptionOrigin, property: PTPPropertyCode
    ) {
        androidControlCatalog.stabilizationDescriptors[property, default: .init()].optionOrigin =
            origin
    }

    private func descriptorEnumValues(
        _ property: PTPPropertyCode,
        valueByteCount: Int
    ) throws -> [UInt32] {
        let values = try descriptorEnumBytes(property, valueByteCount: valueByteCount)
        return values.map { bytes in
            switch valueByteCount {
            case 1: UInt32(bytes[0])
            case 2: UInt32(ByteCoding.readUInt16LE(bytes, at: 0))
            default: ByteCoding.readUInt32LE(bytes, at: 0)
            }
        }
    }

    private func descriptorEnumBytes(
        _ property: PTPPropertyCode,
        valueByteCount: Int
    ) throws -> [[UInt8]] {
        let form = try writableDescriptorForm(property, valueByteCount: valueByteCount)
        guard case .enumeration(let values) = form else {
            throw PTPIPClientSessionError.unwritablePropertyDescriptor(property.rawValue)
        }
        return values
    }

    private func writableDescriptorForm(
        _ property: PTPPropertyCode,
        valueByteCount: Int
    ) throws -> AndroidWritableDescriptorForm {
        let descriptor = try readPropertyDescriptor(property)
        if Self.tracksStabilizationDescriptor(property) {
            let observed = NikonScalarPropertyDescriptor.parse(
                descriptor, property: property.rawValue, valueByteCount: valueByteCount)
            recordStabilizationDescriptor(
                .init(outcome: observed == nil ? .malformed : .described, descriptor: observed),
                property: property)
        }
        return try Self.writableDescriptorForm(
            descriptor,
            property: property,
            valueByteCount: valueByteCount)
    }

    /// Validates a DevicePropDesc / DevicePropDescEx dataset before any value becomes a write
    /// capability. Accepts both:
    /// - **Ex / FakeZR shape:** UINT32 property code + UINT16 type + GetSet + defaults…
    /// - **Standard 16-bit shape:** UINT16 property code (e.g. `0xD0A0`) + UINT16 type + …
    /// which real Nikon bodies use for some movie properties over `GetDevicePropDescEx`.
    private static func writableDescriptorForm(
        _ descriptor: Data,
        property: PTPPropertyCode,
        valueByteCount: Int
    ) throws -> AndroidWritableDescriptorForm {
        guard
            let observed = NikonScalarPropertyDescriptor.parse(
                descriptor, property: property.rawValue, valueByteCount: valueByteCount)
        else {
            throw PTPIPClientSessionError.invalidPropertyDescriptor(property.rawValue)
        }
        guard observed.writable else {
            throw PTPIPClientSessionError.unwritablePropertyDescriptor(property.rawValue)
        }
        switch observed.form {
        case .none:
            throw PTPIPClientSessionError.unwritablePropertyDescriptor(property.rawValue)
        case .range(let minimum, let maximum, let step):
            return .range(minimum: minimum, maximum: maximum, step: step)
        case .enumeration(let values):
            return .enumeration(values)
        }
    }

    /// Reads a property and decodes it through the core: battery level comes
    /// back as a percentage string (`"80"`), anything else as the raw
    /// little-endian value in hex (`"0x0"`) until its decoder is wired up.
    public func readPropertyDisplayValue(code: UInt32) throws -> String {
        guard let property = PTPPropertyCode(rawValue: code) else {
            throw PTPIPClientSessionError.unsupportedProperty(code)
        }
        let data = try readProperty(property)
        let snapshot = PTPCameraPropertySnapshot().applying(property: property, data: data)
        if property == .batteryLevel, let percent = snapshot.batteryPercent {
            return "\(percent)"
        }
        // ponytail: generic hex fallback; per-property display decoding grows
        // with the monitor UI slice; the raw value is what HW validation needs.
        var value: UInt64 = 0
        for byte in Array(data).prefix(8).reversed() {
            value = value << 8 | UInt64(byte)
        }
        return "0x\(Self.hexString(value))"
    }

    /// Refreshes the semantic Android monitor readback without exposing a PTP
    /// property ID or encoded bytes to Kotlin.
    ///
    /// Bootstrap runs a **full** live-monitor property burst plus storage and
    /// control descriptors so AF mode, lens, subject, audio, and VR land before
    /// the first live-view frame is shown. The Android shell holds the feed
    /// until that burst finishes. Subsequent `.next` calls resume one-property
    /// round-robin (codec kept immediately before screen-size). Polling never
    /// disconnects the session on a body-specific unsupported field.
    public func refreshAndroidPropertySnapshot(
        _ request: AndroidCameraPropertyRefreshRequest
    ) -> AndroidCameraPropertyReadback {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            return androidPropertyReadback(result: .mediaBusy)
        }

        switch request {
        case .bootstrap:
            // A poisoned channel can fail even the selector read. Preserve the observed
            // domain but never attribute the previous bootstrap's attempts to this one.
            for property in [PTPPropertyCode.movieVibrationReduction, .electronicVR] {
                androidControlCatalog.stabilizationDescriptors[property]?.latestAttempt =
                    .init(outcome: .notAttempted)
            }
            // Read the photo/video selector FIRST so a body connected in photo
            // mode seeds the stills set (aperture, metering, shots remaining,
            // quality…) instead of the movie properties it doesn't fill there.
            var result = refreshAndroidProperty(.liveViewSelector)
            let order = Self.androidBootstrapPollOrder(
                captureSelector: androidPropertySnapshot.captureSelector)
            // Full order; same set as steady-state poll, read back-to-back
            // so the operator does not wait ~30s for focus/lens/subject.
            for property in order where property != .liveViewSelector {
                guard result != .transportFailed else { break }
                result = mergedAndroidPropertyRefreshResult(
                    result, refreshAndroidProperty(property))
            }
            if result != .transportFailed {
                result = mergedAndroidPropertyRefreshResult(result, refreshAndroidStorage())
            }
            if result != .transportFailed {
                result = mergedAndroidPropertyRefreshResult(
                    result, refreshAndroidControlDescriptors())
            }
            // Steady-state `.next` starts after the complete set has been seeded.
            androidPropertyPollIndex = 0
            stageAndroidClockSyncIfDrifted()
            return androidPropertyReadback(result: result)
        case .next(let isRecording):
            consumeAndroidStagedClockSync(isRecording: isRecording)
            // While GetLiveViewImageEx is pumping, every extra PTP transaction
            // steals `transactionLock` and punches a visible hole in the feed
            // (seen as a hitch every ~1.5–3 s). Keep steady-state polls to a
            // single property; defer storage/descriptor/screen-size extras
            // until live view is idle (Command / media / standby).
            // High-priority LiveViewSelector interleave (every other tick) so
            // photo/video chrome flips without waiting a full round-robin cycle.
            let liveViewStreaming = liveViewIsActive()
            let property = PTPPropertyCode.nextMonitorPollProperty(
                pollIndex: androidPropertyPollIndex,
                isRecording: isRecording,
                captureSelector: androidPropertySnapshot.captureSelector,
                order: Self.androidMonitorPollOrder(
                    isRecording: isRecording,
                    captureSelector: androidPropertySnapshot.captureSelector))
            androidPropertyPollIndex &+= 1
            let previousFileType = androidPropertySnapshot.fileType
            let previousSelector = androidPropertySnapshot.captureSelector
            var result = refreshAndroidProperty(property)
            if property == .liveViewSelector,
                result == .accepted,
                androidPropertySnapshot.captureSelector != previousSelector
            {
                // Photo ↔ video flip: QUEUE the new mode's property set instead
                // of bursting it synchronously; a blocked tick held the
                // selector readback hostage for the whole burst, so the chrome
                // itself swapped seconds late. The queue drains in bounded
                // chunks on the following ticks, interleaving with live-view
                // frames; the stream itself is never restarted. Single-flight:
                // a second flip simply replaces the queue.
                androidPendingModeFlipBurst =
                    Self.androidBootstrapPollOrder(
                        captureSelector: androidPropertySnapshot.captureSelector
                    )
                    .filter { $0 != .liveViewSelector }
                // Descriptor domains (apertures for the mounted lens, stills
                // speed enum, photo WB presets, image sizes) are NOT refreshed
                // at flip time; mark them due; the maintenance pass below
                // picks them up once the value queue drains.
                androidDescriptorsDueForModeFlip = true
                androidStorageAttemptsForModeFlip = Self.androidModeFlipStorageAttempts
            }
            // Drain a bounded slice of a pending flip queue each tick; frames
            // keep flowing between ticks and the whole set lands within a few
            // fast Kotlin polls (~1-2 s).
            var flipBudget = Self.androidModeFlipBurstChunk
            while !androidPendingModeFlipBurst.isEmpty,
                flipBudget > 0,
                result != .transportFailed
            {
                let extra = androidPendingModeFlipBurst.removeFirst()
                result = mergedAndroidPropertyRefreshResult(
                    result, refreshAndroidProperty(extra))
                flipBudget -= 1
            }
            // The flip's descriptor pass runs ONCE, only after the value queue
            // drained (chrome + readouts are already live), so the flip itself
            // never blocks on ~24 descriptor reads. [verify-on-HW: pass length
            // vs frame cadence on-body]
            // The storage interval below waits for live view to stop, so the new
            // mode's stills card and ActiveSlot alignment would never land while
            // streaming. One storage read after the queue drains covers a flip.
            if androidPendingModeFlipBurst.isEmpty,
                androidStorageAttemptsForModeFlip > 0,
                result != .transportFailed,
                !isRecording
            {
                let storage = refreshAndroidStorage()
                androidStorageAttemptsForModeFlip =
                    storage == .accepted ? 0 : androidStorageAttemptsForModeFlip - 1
                result = mergedAndroidPropertyRefreshResult(result, storage)
            }
            if androidPendingModeFlipBurst.isEmpty,
                androidDescriptorsDueForModeFlip,
                result != .transportFailed,
                !isRecording
            {
                androidDescriptorsDueForModeFlip = false
                result = mergedAndroidPropertyRefreshResult(
                    result, refreshAndroidControlDescriptors())
            }
            if property == .movieFileType,
                result == .accepted,
                androidPropertySnapshot.fileType != previousFileType
            {
                result = mergedAndroidPropertyRefreshResult(
                    result,
                    refreshAndroidScreenSizeAfterCodecChange()
                )
            }
            // Body-side REC dial: re-sample MovScreenSize when the feed is not
            // owning the wire. During live view, trust DevicePropChanged + the
            // regular round-robin slot for D0A0 instead of a dual hit.
            if !liveViewStreaming,
                !isRecording,
                result != .transportFailed,
                property != .movieRecordScreenSize,
                androidPropertyPollIndex % 3 == 0
            {
                result = mergedAndroidPropertyRefreshResult(
                    result, refreshAndroidProperty(.movieRecordScreenSize))
            }
            if !liveViewStreaming,
                result != .transportFailed,
                CameraMonitorPollPolicy.isDue(
                    lastRefreshAt: androidLastStorageRefreshAt,
                    now: Date(),
                    interval: CameraMonitorPollPolicy.storageRefreshInterval)
            {
                result = mergedAndroidPropertyRefreshResult(result, refreshAndroidStorage())
            }
            if !liveViewStreaming,
                result != .transportFailed,
                !isRecording,
                CameraMonitorPollPolicy.isDue(
                    lastRefreshAt: androidLastDescriptorRefreshAt,
                    now: Date(),
                    interval: CameraMonitorPollPolicy.descriptorRefreshInterval)
            {
                result = mergedAndroidPropertyRefreshResult(
                    result, refreshAndroidControlDescriptors())
            }
            return androidPropertyReadback(result: result)
        case .evIndicator:
            // While the EV tool is on, the needle reads on its own fast Kotlin
            // cadence between round-robin ticks; a needle visited once per full
            // property cycle lags the meter by minutes. The lit-state gate
            // refreshes on a slow stride, like the iOS fast poll.
            androidEVIndicatorPollTick &+= 1
            return androidPropertyReadback(
                result: refreshAndroidProperty(
                    androidEVIndicatorPollTick.isMultiple(of: 8)
                        ? .exposureIndicateLightup : .exposureIndicateStatus))
        case .selector:
            // Read only the photo/video selector at a sub-second Kotlin cadence so
            // the chrome flips ~1s after the body's lever without the 3s heavy-poll
            // wait. On a flip, QUEUE the new mode's value burst exactly as the
            // `.next` path does; otherwise this fast read updates the cached
            // selector first and the round-robin never sees the change, so the new
            // mode's aperture/metering/quality readouts would never refresh. The
            // queue drains on the following (Kotlin-accelerated) `.next` ticks.
            let previousSelector = androidPropertySnapshot.captureSelector
            let result = refreshAndroidProperty(.liveViewSelector)
            if result == .accepted,
                androidPropertySnapshot.captureSelector != previousSelector
            {
                androidPendingModeFlipBurst =
                    Self.androidBootstrapPollOrder(
                        captureSelector: androidPropertySnapshot.captureSelector
                    )
                    .filter { $0 != .liveViewSelector }
                androidDescriptorsDueForModeFlip = true
                androidStorageAttemptsForModeFlip = Self.androidModeFlipStorageAttempts
            }
            return androidPropertyReadback(result: result)
        case .autoExposure:
            // Nikon often does not announce auto-exposure shutter/ISO (#268 round
            // three). One rotating camera-owned readout, same cheap-tick shape as
            // the EV needle. Empty set (M + manual ISO) is a no-op; no PTP.
            guard
                let property = CameraAutoExposureReadouts.nextProperty(
                    pollIndex: androidAutoExposurePollTick,
                    snapshot: androidPropertySnapshot)
            else {
                return androidPropertyReadback(result: .accepted)
            }
            androidAutoExposurePollTick &+= 1
            return androidPropertyReadback(result: refreshAndroidProperty(property))
        case .propertyChanged(let rawCode):
            // Gate on the movie ∪ photo monitor union, not the movie order alone: photo chrome
            // watches `fNumber` / `stillShutterSpeed` / `imageSize`, none of which appear in
            // `liveMonitorPollOrder`, so the old gate silently dropped every photo-mode
            // camera-side change and left the readouts to the ~20 s round-robin.
            guard let property = PTPPropertyCode(rawValue: rawCode),
                PTPPropertyCode.isMonitoredChange(property)
            else {
                // The event stream preserves unknown properties for callers,
                // but a raw event alone is not evidence that this readback
                // model knows how to decode one.
                return androidPropertyReadback(result: .accepted)
            }
            let result = refreshAndroidProperty(property)
            // Codec change still rebuilds the rate domain; a plain D0A0 value change only
            // needs the value read above (plus live-pack reconcile inside that read).
            guard property == .movieFileType, result == .accepted else {
                return androidPropertyReadback(result: result)
            }
            return androidPropertyReadback(
                result: mergedAndroidPropertyRefreshResult(
                    result,
                    refreshAndroidScreenSizeAfterCodecChange()
                )
            )
        }
    }

    /// Performs one shared-core property read and updates only that decoded
    /// field in the accumulated Android snapshot.
    private func refreshAndroidProperty(
        _ property: PTPPropertyCode
    ) -> AndroidCameraPropertyRefreshResult {
        if property == .activePicCtrlItem || property == .movieActivePicCtrlItem {
            refreshAndroidPictureControlNamesIfStale()
        }
        do {
            let data = try readProperty(property)
            guard property != .movieRecordScreenSize || data.count >= 8 else {
                androidScreenSizeReadbackIsCurrent = false
                return .transportFailed
            }
            guard property != .movieFileType || data.count >= 4 else {
                return .transportFailed
            }
            let previousFileType = androidPropertySnapshot.fileType
            let previousISODomain = androidISODomain
            androidPropertySnapshot = androidPropertySnapshot.applying(
                property: property, data: data)
            // A new codec, tone or base circuit lists other ISO values: re-read them before this
            // readback returns rather than on the slow descriptor cadence (OpenCine #433).
            if androidControlCatalog.isComplete, androidISODomain != previousISODomain {
                androidISODescriptorsDue = true
            }
            if property == .movieRecordScreenSize {
                androidScreenSizeReadbackIsCurrent = true
            } else if property == .movieFileType,
                previousFileType != nil,
                androidPropertySnapshot.fileType != previousFileType
            {
                androidScreenSizeReadbackIsCurrent = false
            }
            return .accepted
        } catch let error as PTPIPClientSessionError {
            switch error {
            case .mediaModeActive, .mediaModeRequired:
                return .mediaBusy
            case .operationRejected, .unsupportedProperty:
                // Optional reads: a body without one keeps it unknown and must not degrade the
                // whole refresh. They are a per-codec movie tone property, the movie AF speed
                // settings, the magnifier (refused outside live view, Not_LiveView), the power
                // zoom lens flag and Hi-Res Zoom (only some bodies and lenses answer), UserMode
                // (only a body with U banks has it), video exposure compensation (older bodies
                // lack it), the timecode settings, the video card slot (Z fc has none), each
                // stills AF-area property (a first-generation body has only 0x501C, every later
                // one only 0xD05D) and the video Picture Control (older bodies lack it, and ZR
                // refuses it with N-Log, HLG and R3D NE).
                return NikonMovieToneCapability.toneProperties.contains(property)
                    || NikonMovieAutofocus.properties.contains(property)
                    || property == .liveViewZoomArea
                    || property == .lensTypeML || property == .hiResZoom
                    || property == .userMode || property == .movieExposureBiasCompensation
                    || NikonTimecodeSettings.properties.contains(property)
                    || property == .movieRecordDestination
                    || property == .focusMeteringMode || property == .stillFocusMeteringMode
                    || property == .movieActivePicCtrlItem
                    ? .accepted : .unsupported
            default:
                return .transportFailed
            }
        } catch {
            return .transportFailed
        }
    }

    /// Refreshes every valid card at the shared core's slow storage cadence.
    private func refreshAndroidStorage() -> AndroidCameraPropertyRefreshResult {
        do {
            let enumerated = try readAllStorageInfo()
            // The physical slot lives in the storage ID's high word (0x000X0001); the
            // enumerated order does NOT follow it (the second card can arrive appended
            // via the vendor storage list), which would label slot 1's card "SLOT 2" in
            // the media chips. The shared readout numbers by physical slot and keeps list
            // order for IDs without the slot-word pattern. [verify-on-HW]
            let readout = NikonCardSlotReadout(
                storage: enumerated,
                primarySlot: slotDescriptor(.primarySlot),
                activeSlot: slotDescriptor(.activeSlot))
            let slots = readout.cards.map {
                AndroidCameraStorageSlot(
                    storageID: $0.storageID, slotNumber: $0.slot, storage: $0.info)
            }
            // The shots counter follows the stills card, and in photo mode a remote release
            // is pointed at it when the body lets the host choose (ZT-04/ZT-05). An empty read
            // applies too, so a removed card's count does not linger.
            androidPropertySnapshot = androidPropertySnapshot.applyingCardSlots(readout)
            guard !slots.isEmpty else {
                androidStorageInfo = nil
                androidStorageSlots = []
                return .unsupported
            }
            androidStorageSlots = slots
            if androidPropertySnapshot.captureSelector == .photo,
                let value = readout.activeSlotAlignment
            {
                try? writeCameraProperty(
                    PTPCameraPropertyWrite(property: .activeSlot, data: Data(value)))
            }
            // The single-card readout is the stills card in photo mode and the video card in
            // video; otherwise it keeps the camera's enumeration-first card, independent of the
            // display sort.
            androidStorageInfo =
                readout.readoutCard(
                    photo: androidPropertySnapshot.captureSelector == .photo,
                    movieRecordSlot: androidPropertySnapshot.movieRecordSlot)?.info
                ?? enumerated.first?.info
            androidLastStorageRefreshAt = Date()
            return .accepted
        } catch let error as PTPIPClientSessionError {
            switch error {
            case .mediaModeActive, .mediaModeRequired:
                return .mediaBusy
            case .operationRejected:
                return .unsupported
            default:
                return .transportFailed
            }
        } catch {
            return .transportFailed
        }
    }

    /// Refreshes each Android control descriptor independently. A body may
    /// advertise only a subset; one unsupported descriptor must not hide the
    /// valid controls that follow it.
    private func refreshAndroidControlDescriptors() -> AndroidCameraPropertyRefreshResult {
        // Build one new capability generation under commandLifecycleLock. Callers never observe a
        // half-built catalog: either the new generation becomes complete, or the previous complete
        // generation is retained. A single descriptor parse failure must not wipe every control.
        let previousCatalog = androidControlCatalog
        let previousTint = androidWhiteBalanceTint
        androidControlCatalog = AndroidRawControlCatalog()
        // Preserve only the last valid source fact across generations. Effective domains and
        // their origins still rebuild exactly as before, independently of this UI access evidence.
        for property in [PTPPropertyCode.movieVibrationReduction, .electronicVR] {
            androidControlCatalog.stabilizationDescriptors[property] = NikonDescriptorEvidence(
                lastValidObservation: previousCatalog.stabilizationDescriptors[property]?
                    .lastValidObservation)
        }
        androidWhiteBalanceTint = nil
        // Descriptors relevant to the connected mode: a rejection here is a real capability
        // gap and counts toward the aggregate result.
        let refreshers: [() throws -> Void] = [
            refreshAndroidScreenSizeDescriptor,
            refreshAndroidFileTypeDescriptor,
            refreshAndroidApertureDescriptor,
            refreshAndroidWhiteBalanceKelvinDescriptor,
            refreshAndroidWhiteBalanceModeDescriptor,
            refreshAndroidFocusModeDescriptor,
            refreshAndroidFocusAreaDescriptor,
            refreshAndroidFocusSubjectDescriptor,
            refreshAndroidAudioSensitivityDescriptor,
            refreshAndroidAudioInputDescriptor,
            refreshAndroidWindFilterDescriptor,
            refreshAndroidAttenuatorDescriptor,
            refreshAndroidAudio32BitFloatDescriptor,
            refreshAndroidShutterAngleDescriptor,
            refreshAndroidShutterSpeedDescriptor,
            refreshAndroidBaseISODescriptor,
            refreshAndroidShutterModeDescriptor,
            refreshAndroidShutterLockDescriptor,
            refreshAndroidWhiteBalanceTintDescriptor,
            refreshAndroidVibrationReductionDescriptor,
            refreshAndroidElectronicVRDescriptor,
        ]
        // Photo-mode enums (stills shutter / photo WB presets / image sizes). The body rejects
        // these whenever it is in movie mode; an EXPECTED, mode-dependent omission, not a
        // capability gap. Their rejection must NOT make the whole snapshot report `.unsupported`
        // (on a real ZR in movie mode it otherwise always would, since these are always rejected
        // there); the catalog fields simply stay empty until a photo-mode refresh fills them.
        // Only a dead transport / media contention during them is still terminal.
        let crossModeOptionalRefreshers: [() throws -> Void] = [
            refreshAndroidStillShutterDescriptor,
            refreshAndroidStillWhiteBalanceDescriptor,
            refreshAndroidImageSizeDescriptor,
            // The photo-mode function pickers (#274). Optional for the same reason as the three
            // above: a body in movie mode rejects them, which is a mode-dependent omission, not a
            // capability gap. `ExposureProgramMode` sits here too; several bodies expose it as a
            // dial-only readout and reject the describe, and that must not downgrade the refresh.
            refreshAndroidExposureModeDescriptor,
            refreshAndroidUserModeDescriptor,
            refreshAndroidDriveDescriptor,
            refreshAndroidMeteringDescriptor,
            refreshAndroidPictureControlDescriptor,
            refreshAndroidRawCompressionDescriptor,
            // The magnifier: a body outside live view or without it rejects the describe.
            refreshAndroidFocusPunchDescriptor,
            // Per-codec movie tone: bodies without these properties reject the describe.
            refreshAndroidMovieToneDescriptors,
            // Hi-Res Zoom is a video menu item only some bodies have.
            refreshAndroidHiResZoomDescriptor,
            // Exposure compensation: the ZR rejects each side's property on the other side.
            refreshAndroidExposureCompensationDescriptors,
            // ISO lists: each movie property is refused in the other codec family, and bodies
            // without them keep the ladders.
            refreshAndroidISODescriptors,
            // The video card slot: the Z fc has no such property and rejects the describe.
            refreshAndroidMovieRecordSlotDescriptor,
        ]
        var result: AndroidCameraPropertyRefreshResult = .accepted
        for refresh in refreshers {
            do {
                try refresh()
            } catch let error as PTPIPClientSessionError {
                result = mergedAndroidPropertyRefreshResult(
                    result, androidDescriptorResult(for: error))
            } catch {
                result = .transportFailed
            }
            // Keep walking independent descriptors after unsupported/rejected forms so one
            // body-specific omission cannot hide the rest. Only a dead transport aborts early.
            if result == .transportFailed || result == .mediaBusy { break }
        }
        for refresh in crossModeOptionalRefreshers
        where result != .transportFailed && result != .mediaBusy {
            do {
                try refresh()
            } catch let error as PTPIPClientSessionError {
                // An expected movie-mode rejection of a photo-only enum does not downgrade the
                // result; only a dead transport / media contention is terminal here.
                let optional = androidDescriptorResult(for: error)
                if optional == .transportFailed || optional == .mediaBusy {
                    result = mergedAndroidPropertyRefreshResult(result, optional)
                }
            } catch {
                result = .transportFailed
            }
        }
        if result == .transportFailed || result == .mediaBusy {
            // Prefer the last complete catalog over a blank generation so open pickers keep working
            // across a transient GetDevicePropDescEx glitch while live view holds the channel.
            let attempted = androidControlCatalog.stabilizationDescriptors
            if previousCatalog.isComplete {
                androidControlCatalog = previousCatalog
                androidWhiteBalanceTint = previousTint
            } else {
                androidControlCatalog = AndroidRawControlCatalog()
                androidWhiteBalanceTint = nil
            }
            // Roll back domain and provenance together. Latest attempts are explicitly separate
            // and cannot turn an abandoned partial generation into newly advertised evidence.
            for property in [PTPPropertyCode.movieVibrationReduction, .electronicVR] {
                androidControlCatalog.stabilizationDescriptors[property, default: .init()]
                    .latestAttempt =
                    attempted[property]?.latestAttempt ?? .init(outcome: .notAttempted)
                // A successful parsed read in an abandoned generation remains an actual access
                // fact, even when a later failure restores an older effective catalog.
                if let valid = attempted[property]?.lastValidObservation {
                    androidControlCatalog.stabilizationDescriptors[property, default: .init()]
                        .lastValidObservation = valid
                }
            }
        } else {
            androidControlCatalog.isComplete = true
            androidLastDescriptorRefreshAt = Date()
        }
        return result
    }

    private func refreshAndroidScreenSizeDescriptor() throws {
        // Build the next domain off to the side so a failed re-read never blanks a still-valid
        // catalog (body-side REC changes re-enter here frequently).
        let descriptor = try readPropertyDescriptor(.movieRecordScreenSize)
        // Prefer the strict Ex-shaped parser (FakeZR + well-formed bodies). Real ZR firmware
        // sometimes returns a standard 16-bit DevicePropDesc for 0xD0A0 that fails the
        // 32-bit header check; fall back to the shared-core scan that finds the enum
        // form flag anywhere in the payload so REC options stay writable.
        //
        // HARD RULE: never invent packed MovScreenSize values. Writing an unadvertised
        // combination (lab fallbacks / bit-spliced fps) can reboot a Nikon ZR. Only the
        // exact 8-byte enum entries from this descriptor may become write targets.
        let parsed: [PTPCameraScreenSizeMode]
        do {
            let form = try Self.writableDescriptorForm(
                descriptor,
                property: .movieRecordScreenSize,
                valueByteCount: 8)
            guard case .enumeration(let values) = form else {
                throw PTPIPClientSessionError.unwritablePropertyDescriptor(
                    PTPPropertyCode.movieRecordScreenSize.rawValue)
            }
            parsed = values.compactMap { bytes in
                guard bytes.count >= 8 else { return nil }
                let raw = ByteCoding.readUInt64LE(bytes, at: 0)
                return Self.screenSizeMode(raw: raw)
            }
        } catch {
            let modes = PTPCameraPropertyDecoders.screenSizeModes(fromDescriptor: descriptor)
            guard !modes.isEmpty else { throw error }
            parsed = modes
        }
        guard !parsed.isEmpty else {
            throw PTPIPClientSessionError.unwritablePropertyDescriptor(
                PTPPropertyCode.movieRecordScreenSize.rawValue)
        }
        // Keep the descriptor enum verbatim; same as iOS `cameraScreenModes`. Never rewrite
        // advertised packs from a live readback; write path uses exact catalog raws only.
        androidControlCatalog.screenSizes = parsed
    }

    private static func screenSizeMode(raw: UInt64) -> PTPCameraScreenSizeMode? {
        PTPCameraPropertyDecoders.screenSizeMode(raw: raw)
    }

    private func refreshAndroidFileTypeDescriptor() throws {
        androidControlCatalog.fileTypes = []
        do {
            let modes = PTPCameraPropertyDecoders.fileTypeModes(
                fromEnum: try descriptorEnumValues(.movieFileType, valueByteCount: 4))
            androidControlCatalog.fileTypes =
                modes.isEmpty && usesNikonZRFallbacks
                ? AndroidNikonZRControlFallback.fileTypes : modes
        } catch let error as PTPIPClientSessionError {
            guard usesNikonZRFallbacks, isDescriptorFallbackEligible(error) else { throw error }
            androidControlCatalog.fileTypes = AndroidNikonZRControlFallback.fileTypes
        }
    }

    private func refreshAndroidApertureDescriptor() throws {
        androidControlCatalog.apertures = []
        androidControlCatalog.allowsApertureFallback = false
        androidControlCatalog.apertureDescriptorProperty = nil
        // Photo mode describes the STANDARD aperture property for the mounted
        // lens; the movie enum is not authoritative there (iOS
        // refreshLensApertures routing). A flip marks descriptors due, so the
        // list refetches for the new mode. [verify-on-HW]
        let property = Self.apertureDescriptorProperty(
            captureSelector: androidPropertySnapshot.captureSelector)
        do {
            let raw = try descriptorEnumValues(property, valueByteCount: 2)
            let modes = uniqueUInt16Modes(raw) { value in
                let label = PTPCameraPropertyDecoders.irisFNumber(value)
                return label == "-" ? nil : label
            }
            guard raw.isEmpty || !modes.isEmpty else {
                throw PTPIPClientSessionError.unwritablePropertyDescriptor(
                    property.rawValue)
            }
            androidControlCatalog.apertures = modes
            androidControlCatalog.apertureDescriptorProperty = property
            androidControlCatalog.allowsApertureFallback = raw.isEmpty && usesNikonZRFallbacks
        } catch let error as PTPIPClientSessionError {
            guard usesNikonZRFallbacks, isDescriptorFallbackEligible(error) else { throw error }
            androidControlCatalog.allowsApertureFallback = true
        }
    }

    private func refreshAndroidWhiteBalanceKelvinDescriptor() throws {
        androidControlCatalog.whiteBalanceKelvin = []
        androidControlCatalog.whiteBalanceKelvin = try descriptorModesWithZRFallback(
            fallback: AndroidNikonZRControlFallback.whiteBalanceKelvin
        ) {
            let raw = try descriptorEnumValues(.movieWBColorTemp, valueByteCount: 2)
            return uniqueUInt16Modes(raw) { value in
                (1_000...50_000).contains(value) ? "\(value)K" : nil
            }
        }
    }

    private func refreshAndroidWhiteBalanceModeDescriptor() throws {
        androidControlCatalog.whiteBalanceModes = []
        androidControlCatalog.whiteBalanceModes = try descriptorModesWithZRFallback(
            fallback: AndroidNikonZRControlFallback.whiteBalanceModes
        ) {
            let raw = try descriptorEnumValues(.movieWhiteBalance, valueByteCount: 2)
            return uniqueUInt16Modes(raw) { value in
                let label = PTPCameraPropertyDecoders.whiteBalanceMode(value)
                return label.hasPrefix("0x") ? nil : label
            }
        }
    }

    /// Whether the body is in photo chrome, so the focus family describes the STILLS properties
    /// (AF-A, the dynamic areas, 3D tracking) rather than the movie ones.
    private var androidPrefersPhotographyChrome: Bool {
        StillCapturePolicy.prefersPhotographyChrome(
            selector: androidPropertySnapshot.captureSelector)
    }

    private func refreshAndroidFocusModeDescriptor() throws {
        androidControlCatalog.focusModes = []
        let photography = androidPrefersPhotographyChrome
        let advertised = try descriptorModesWithZRFallback(
            fallback: AndroidNikonZRControlFallback.focusModes
        ) {
            let raw = try descriptorEnumValues(
                photography ? .stillFocusMode : .movieFocusMode, valueByteCount: 1)
            return uniqueUInt8Modes(raw) { value in
                let label =
                    photography
                    ? PTPCameraPropertyDecoders.stillFocusModeD061(value)
                    : PTPCameraPropertyDecoders.movieFocusMode(value)
                return label.hasPrefix("0x") ? nil : label
            }
        }
        // The ZR's movie AF ladder stays selectable after a lens-ring override narrows the
        // descriptor to MF-only; the stills space has its own values and takes the body verbatim.
        androidControlCatalog.focusModes =
            usesNikonZRFallbacks && !photography
            ? mergedModes(AndroidNikonZRControlFallback.focusModes, advertised)
            : advertised
    }

    private func refreshAndroidFocusAreaDescriptor() throws {
        androidControlCatalog.focusAreas = []
        let photography = androidPrefersPhotographyChrome
        // A first-generation body describes its stills AF areas on 0x501C.
        let firstGeneration = androidPropertySnapshot.stillFocusAreaProperty == .focusMeteringMode
        androidControlCatalog.focusAreas = try descriptorModesWithZRFallback(
            fallback: AndroidNikonZRControlFallback.focusAreas
        ) {
            let raw = try descriptorEnumValues(
                photography
                    ? (firstGeneration ? .focusMeteringMode : .stillFocusMeteringMode)
                    : .movieFocusMeteringMode,
                valueByteCount: 2)
            return uniqueUInt16Modes(raw) { value in
                let label =
                    photography
                    ? (firstGeneration
                        ? PTPCameraPropertyDecoders.firstGenerationStillFocusArea(value)
                        : PTPCameraPropertyDecoders.stillFocusArea(value))
                    : PTPCameraPropertyDecoders.movieFocusArea(value)
                return label.hasPrefix("0x") ? nil : label
            }
        }
    }

    private func refreshAndroidFocusSubjectDescriptor() throws {
        androidControlCatalog.focusSubjects = []
        let photography = androidPrefersPhotographyChrome
        androidControlCatalog.focusSubjects = try descriptorModesWithZRFallback(
            fallback: AndroidNikonZRControlFallback.focusSubjects
        ) {
            let raw = try descriptorEnumValues(
                photography ? .afSubjectDetection : .movieAFSubjectDetection, valueByteCount: 1)
            return uniqueUInt8Modes(raw) { value in
                let label = PTPCameraPropertyDecoders.movieAFSubject(value)
                return label.hasPrefix("0x") ? nil : label
            }
        }
    }

    /// The photo-mode function-picker domains: exposure program, the U bank's inner program,
    /// release/drive mode, metering pattern and picture control.
    ///
    /// Every one of these used to be a fixed list in each shell. They are read verbatim; the
    /// body's values in the body's order; with NO fallback merge, because the whole point of
    /// #274 is that a union invents options the connected body does not have (a Zf offered
    /// U1/U2/U3) and an app-chosen order contradicts the body's (Z6III drive: Single, CL, CH,
    /// CH+). An unread domain stays empty and the shells keep a conservative fallback.
    private func refreshAndroidExposureModeDescriptor() throws {
        androidControlCatalog.exposureModes = []
        let raw = try descriptorEnumValues(.exposureProgramMode, valueByteCount: 2)
        androidControlCatalog.exposureModes = uniqueUInt16Modes(raw) { value in
            let label = PTPCameraPropertyDecoders.exposureProgramShort(value)
            // Only positions the MODE drum can write back.
            return PTPCameraPropertyDecoders.exposureProgramCode(for: label) == nil ? nil : label
        }
    }

    private func refreshAndroidUserModeDescriptor() throws {
        androidControlCatalog.userModePrograms = []
        let raw = try descriptorEnumValues(.userMode, valueByteCount: 1)
        androidControlCatalog.userModePrograms = uniqueUInt8Modes(raw) { value in
            let label = PTPCameraPropertyDecoders.userModeProgram(value)
            return PTPCameraPropertyDecoders.userModeProgramCode(for: label) == nil ? nil : label
        }
    }

    private func refreshAndroidDriveDescriptor() throws {
        androidControlCatalog.driveModes = []
        let raw = try descriptorEnumValues(.stillCaptureMode, valueByteCount: 2)
        androidControlCatalog.driveModes = uniqueUInt16Modes(raw) { value in
            StillDriveMode.decode(raw: value)?.label
        }
    }

    private func refreshAndroidMeteringDescriptor() throws {
        androidControlCatalog.meteringModes = []
        let raw = try descriptorEnumValues(.exposureMeteringMode, valueByteCount: 2)
        androidControlCatalog.meteringModes = uniqueUInt16Modes(raw) { value in
            let label = PTPCameraPropertyDecoders.exposureMetering(value)
            return label.hasPrefix("0x") ? nil : label
        }
    }

    private func refreshAndroidMovieToneDescriptors() throws {
        var tones: [PTPPropertyCode: [NikonMovieTone]] = [:]
        defer { androidControlCatalog.movieTones = tones }
        for property in NikonMovieToneCapability.toneProperties {
            let raw: [UInt32]
            do {
                raw = try descriptorEnumValues(property, valueByteCount: 1)
            } catch let error as PTPIPClientSessionError
                where androidDescriptorResult(for: error) == .unsupported
            {
                // A body without this codec family's tone property: skip it, keep the others.
                continue
            }
            let offered = NikonMovieToneCapability.tones(fromEnum: raw)
            if !offered.isEmpty { tones[property] = offered }
        }
    }

    /// The EV values each side lists (0xD1AB video, 0x5010 photo), low to high, and the body's
    /// step (0xD056) for the ladder of a side that lists none. Each read is optional: the ZR
    /// refuses the photo property in video and the video one in photo, and older bodies lack them.
    private func refreshAndroidExposureCompensationDescriptors() throws {
        for photography in [false, true] {
            let property = NikonExposureCompensation.property(photography: photography)
            let labels: [String]
            do {
                labels = NikonExposureCompensation.labels(
                    advertised: try descriptorEnumValues(property, valueByteCount: 2)
                        .map { Int16(truncatingIfNeeded: $0) })
            } catch let error as PTPIPClientSessionError
                where androidDescriptorResult(for: error) == .unsupported
            {
                continue
            }
            if photography {
                androidControlCatalog.stillExposureCompensations = labels
            } else {
                androidControlCatalog.exposureCompensations = labels
            }
        }
        if let step = try? readProperty(.exposureEVStep) {
            androidPropertySnapshot = androidPropertySnapshot.applying(
                property: .exposureEVStep, data: step)
        }
    }

    /// The movie ISO values the body lists for the active codec and the photo ISO values
    /// (ExposureIndexEx), low to high. Each read is optional: the body refuses the movie property
    /// of the other codec family, and a body without one keeps the ladders.
    private func refreshAndroidISODescriptors() throws {
        androidISODescriptorsDue = false
        let codec = androidPropertySnapshot.fileType ?? ""
        for property in [ISOPickerPolicy.descriptorProperty(codec: codec), .exposureIndexEx] {
            do {
                androidControlCatalog.isos[property] = ISOPickerPolicy.labels(
                    advertised: try descriptorEnumValues(property, valueByteCount: 4))
            } catch let error as PTPIPClientSessionError
                where androidDescriptorResult(for: error) == .unsupported
            {
                androidControlCatalog.isos[property] = nil
            }
        }
    }

    private func refreshAndroidPictureControlDescriptor() throws {
        androidControlCatalog.pictureControls = []
        let raw = try descriptorEnumValues(.activePicCtrlItem, valueByteCount: 2)
        androidControlCatalog.pictureControls = uniqueUInt16Modes(raw) { value in
            let label = PTPCameraPropertyDecoders.pictureControl(value)
            return label.hasPrefix("0x") ? nil : label
        }
    }

    /// The NEF (RAW) recording menu. First-generation Z bodies use the Compressed/Uncompressed
    /// pair and reject the modern trio, so the chips must come from the body, not a union.
    private func refreshAndroidRawCompressionDescriptor() throws {
        androidControlCatalog.rawCompressions = []
        let raw = try descriptorEnumValues(.rawCompressionType, valueByteCount: 1)
        androidControlCatalog.rawCompressions = uniqueUInt8Modes(raw) { value in
            let label = PTPCameraPropertyDecoders.rawCompression(value)
            return label.hasPrefix("0x") ? nil : label
        }
    }

    /// The Focus Punch ladder: the body's own zoom areas, one per magnification.
    private func refreshAndroidFocusPunchDescriptor() throws {
        androidControlCatalog.focusPunchSteps = []
        let raw = try descriptorEnumValues(.liveViewZoomArea, valueByteCount: 2)
        androidControlCatalog.focusPunchSteps = NikonFocusPunch.ladder(descriptorValues: raw)
    }

    private func refreshAndroidAudioSensitivityDescriptor() throws {
        androidControlCatalog.audioSensitivities = []
        androidControlCatalog.audioSensitivities = try descriptorModesWithZRFallback(
            fallback: AndroidNikonZRControlFallback.audioSensitivities
        ) {
            let raw = try descriptorEnumValues(.movieAudioInputSensitivity, valueByteCount: 1)
            return uniqueUInt8Modes(raw) { value in
                let label = PTPCameraPropertyDecoders.audioInputSensitivity(value)
                return PTPCameraPropertyDecoders.audioInputSensitivityCode(for: label) == nil
                    ? nil : label
            }
        }
    }

    private func refreshAndroidAudioInputDescriptor() throws {
        androidControlCatalog.audioInputs = []
        androidControlCatalog.audioInputs = try descriptorModesWithZRFallback(
            fallback: AndroidNikonZRControlFallback.audioInputs
        ) {
            let raw = try descriptorEnumValues(.audioInputSelection, valueByteCount: 1)
            return uniqueUInt8Modes(raw) { value in
                let label = PTPCameraPropertyDecoders.audioInputSelection(value)
                return label.hasPrefix("0x") ? nil : label
            }
        }
    }

    private func refreshAndroidWindFilterDescriptor() throws {
        androidControlCatalog.windFilters = []
        androidControlCatalog.windFilters = try refreshAndroidOnOffDescriptor(
            .movWindNoiseReduction)
    }

    private func refreshAndroidAttenuatorDescriptor() throws {
        androidControlCatalog.attenuators = []
        androidControlCatalog.attenuators = try refreshAndroidOnOffDescriptor(.movieAttenuator)
    }

    private func refreshAndroidAudio32BitFloatDescriptor() throws {
        androidControlCatalog.audio32BitFloat = []
        androidControlCatalog.audio32BitFloat = try refreshAndroidOnOffDescriptor(
            .movie32BitFloatAudioRecording)
    }

    private func refreshAndroidOnOffDescriptor(
        _ property: PTPPropertyCode
    ) throws -> [AndroidRawControlMode<UInt8>] {
        try descriptorModesWithZRFallback(fallback: AndroidNikonZRControlFallback.onOff) {
            let raw = try descriptorEnumValues(property, valueByteCount: 1)
            return uniqueUInt8Modes(raw) { value in
                guard value == 0 || value == 1 else { return nil }
                return PTPCameraPropertyDecoders.onOffLabel(value)
            }
        }
    }

    /// Hi-Res Zoom's Off / On domain. No ZR fallback: a body that does not describe it has none.
    private func refreshAndroidHiResZoomDescriptor() throws {
        androidControlCatalog.hiResZoom = []
        let raw = try descriptorEnumValues(.hiResZoom, valueByteCount: 1)
        androidControlCatalog.hiResZoom = uniqueUInt8Modes(raw) { value in
            value <= 1 ? NikonHiResZoom.label(raw: value) : nil
        }
    }

    /// The video slots the body offers (`MovieRecordDestination`), labelled "Slot 1" / "Slot 2".
    private func refreshAndroidMovieRecordSlotDescriptor() throws {
        androidControlCatalog.movieRecordSlots = []
        let raw = try descriptorEnumValues(.movieRecordDestination, valueByteCount: 1)
        androidControlCatalog.movieRecordSlots = uniqueUInt8Modes(raw) { value in
            NikonCardSlots.movieRecordSlot(raw: value).map(NikonCardSlots.label(slot:))
        }
    }

    private func refreshAndroidShutterAngleDescriptor() throws {
        androidControlCatalog.shutterAngles = []
        let raw = try descriptorEnumValues(.movieShutterAngle, valueByteCount: 4)
        androidControlCatalog.shutterAngles = uniqueUInt32Modes(raw) {
            PTPCameraPropertyDecoders.shutterAngle(Int32(bitPattern: $0))
        }
    }

    private func refreshAndroidShutterSpeedDescriptor() throws {
        androidControlCatalog.shutterSpeeds = []
        let raw = try descriptorEnumValues(.movieShutterSpeed, valueByteCount: 4)
        androidControlCatalog.shutterSpeeds = uniqueUInt32Modes(raw) { value in
            let label = PTPCameraPropertyDecoders.shutterSpeed(value)
            return label.contains("/") ? label : nil
        }
    }

    private func refreshAndroidBaseISODescriptor() throws {
        androidControlCatalog.baseISO = []
        androidControlCatalog.baseISO = try descriptorModesWithZRFallback(
            fallback: AndroidNikonZRControlFallback.baseISO
        ) {
            let raw = try descriptorEnumValues(.movieBaseISO, valueByteCount: 1)
            return uniqueUInt8Modes(raw) { value in
                let label = PTPCameraPropertyDecoders.baseISO(value)
                return label.hasPrefix("0x") ? nil : label
            }
        }
    }

    private func refreshAndroidShutterModeDescriptor() throws {
        androidControlCatalog.shutterModes = []
        let raw = try descriptorEnumValues(.movieShutterMode, valueByteCount: 1)
        androidControlCatalog.shutterModes = uniqueUInt8Modes(raw) { value in
            guard value == 1 || value == 2 else { return nil }
            return PTPCameraPropertyDecoders.shutterMode(value) == .speed ? "Speed" : "Angle"
        }
    }

    private func refreshAndroidShutterLockDescriptor() throws {
        androidControlCatalog.shutterLocks = []
        let raw = try descriptorEnumValues(.movieTVLockSetting, valueByteCount: 1)
        androidControlCatalog.shutterLocks = uniqueUInt8Modes(raw) { value in
            switch value {
            case 0: "Unlocked"
            case 1: "Locked"
            default: nil
            }
        }
    }

    private func refreshAndroidStillShutterDescriptor() throws {
        // The body enumerates stills speeds valid for the active program/flash
        // state (fraction-packed `ShutterSpeed` plus the Bulb/Time sentinels).
        // Sentinels a picker cannot re-encode are dropped like iOS. [verify-on-HW]
        androidControlCatalog.stillShutterSpeeds = []
        let raw = try descriptorEnumValues(Self.stillShutterOptionsProperty, valueByteCount: 4)
        androidControlCatalog.stillShutterSpeeds = uniqueUInt32Modes(raw) { value in
            let label = PTPCameraPropertyDecoders.stillShutterLabel(value)
            guard PTPCameraPropertyDecoders.stillShutterRaw(for: label) != nil else {
                return nil
            }
            return label
        }
    }

    private func refreshAndroidStillWhiteBalanceDescriptor() throws {
        // Photo WB preset enum (`WhiteBalance` 0x5005); the photography popup's
        // Preset drum follows it, mirroring iOS's stills WB option source.
        androidControlCatalog.stillWhiteBalanceModes = []
        let raw = try descriptorEnumValues(
            Self.stillWhiteBalanceOptionsProperty, valueByteCount: 2)
        androidControlCatalog.stillWhiteBalanceModes = uniqueUInt16Modes(raw) { value in
            let label = PTPCameraPropertyDecoders.whiteBalanceMode(value)
            return label.hasPrefix("0x") ? nil : label
        }
    }

    private func refreshAndroidImageSizeDescriptor() throws {
        // `ImageSize` is a string enumeration ("Size L" / resolution strings);
        // the SIZE picker offers the exact strings and writes them verbatim.
        androidControlCatalog.imageSizes = []
        let descriptor = try readPropertyDescriptor(Self.stillImageSizeOptionsProperty)
        androidControlCatalog.imageSizes =
            PTPCameraPropertyDecoders.devicePropDescStringEnumValues(data: descriptor)
    }

    private func refreshAndroidWhiteBalanceTintDescriptor() throws {
        androidControlCatalog.whiteBalanceTints = []
        androidWhiteBalanceTint = nil
        guard
            let mode = androidPropertySnapshot.wbMode,
            let property = WhiteBalanceTint.tuneProperty(
                forWBModeLabel: mode,
                // Photo mode fine-tunes the stills pad family (iOS routes by
                // the snapshot's selector). [verify-on-HW]
                photography: StillCapturePolicy.prefersPhotographyChrome(
                    selector: androidPropertySnapshot.captureSelector))
        else {
            return
        }
        let descriptor = try writableDescriptorForm(property, valueByteCount: 2)
        androidControlCatalog.whiteBalanceTints = Self.whiteBalanceTintModes(
            fromDescriptor: descriptor)
        let data = try readProperty(property)
        guard data.count >= 2 else { return }
        let raw = UInt16(data[0]) | UInt16(data[1]) << 8
        guard let cells = WhiteBalanceTint.cells(fromPropertyValue: raw) else { return }
        androidWhiteBalanceTint = WhiteBalanceTint.label(
            amberBlueCell: cells.amberBlue,
            greenMagentaCell: cells.greenMagenta)
    }

    private func refreshAndroidVibrationReductionDescriptor() throws {
        androidControlCatalog.vibrationReduction = []
        androidControlCatalog.vibrationReduction = try descriptorModesWithZRFallback(
            fallback: AndroidNikonZRControlFallback.vibrationReduction,
            onFallback: {
                self.setStabilizationOptionOrigin(
                    .legacyFallback, property: .movieVibrationReduction)
            }
        ) {
            let raw = try descriptorEnumValues(.movieVibrationReduction, valueByteCount: 1)
            setStabilizationOptionOrigin(.descriptor, property: .movieVibrationReduction)
            return uniqueUInt8Modes(raw) { value in
                let label = PTPCameraPropertyDecoders.movieVibrationReduction(value)
                return label.hasPrefix("0x") ? nil : label
            }
        }
    }

    private func refreshAndroidElectronicVRDescriptor() throws {
        androidControlCatalog.electronicVR = []
        androidControlCatalog.electronicVR = try descriptorModesWithZRFallback(
            fallback: AndroidNikonZRControlFallback.onOff,
            onFallback: {
                self.setStabilizationOptionOrigin(.legacyFallback, property: .electronicVR)
            }
        ) {
            let raw = try descriptorEnumValues(.electronicVR, valueByteCount: 1)
            setStabilizationOptionOrigin(.descriptor, property: .electronicVR)
            return uniqueUInt8Modes(raw) { value in
                guard value == 0 || value == 1 else { return nil }
                return PTPCameraPropertyDecoders.onOffLabel(value)
            }
        }
    }

    private func androidDescriptorResult(
        for error: PTPIPClientSessionError
    ) -> AndroidCameraPropertyRefreshResult {
        switch error {
        case .mediaModeActive, .mediaModeRequired: .mediaBusy
        // A malformed or unwritable *single* DevicePropDesc must not abort the whole catalog
        // refresh as a transport failure; that wiped ISO/WB/REC domains after one bad D0A0.
        case .operationRejected, .unsupportedProperty, .unwritablePropertyDescriptor,
            .invalidPropertyDescriptor:
            .unsupported
        default: .transportFailed
        }
    }

    /// Uses a known ZR control domain only when this connected body identifies as a Nikon ZR and
    /// its descriptor is omitted, rejected, or temporarily empty. Other models fail closed.
    private func descriptorModesWithZRFallback<Value>(
        fallback: [AndroidRawControlMode<Value>],
        onFallback: () -> Void = {},
        load: () throws -> [AndroidRawControlMode<Value>]
    ) throws -> [AndroidRawControlMode<Value>]
    where Value: FixedWidthInteger & Sendable {
        do {
            let advertised = try load()
            if !advertised.isEmpty || !usesNikonZRFallbacks { return advertised }
            onFallback()
            return fallback
        } catch let error as PTPIPClientSessionError {
            guard usesNikonZRFallbacks, isDescriptorFallbackEligible(error) else {
                throw error
            }
            onFallback()
            return fallback
        }
    }

    private func isDescriptorFallbackEligible(_ error: PTPIPClientSessionError) -> Bool {
        switch error {
        // Real ZR firmware often returns DevicePropDesc layouts the strict Ex parser rejects
        // (16-bit headers, unexpected padding). Treat those like an omitted domain so ZR-only
        // ladders can still open. `unwritablePropertyDescriptor` (getSet=0) stays fail-closed;
        // the body explicitly said the property is not settable; do not invent writes.
        case .operationRejected, .unsupportedProperty, .invalidPropertyDescriptor:
            true
        default: false
        }
    }

    private func mergedModes<Value>(
        _ preferred: [AndroidRawControlMode<Value>],
        _ fallback: [AndroidRawControlMode<Value>]
    ) -> [AndroidRawControlMode<Value>]
    where Value: FixedWidthInteger & Sendable {
        var seen = Set<String>()
        return (preferred + fallback).filter { seen.insert($0.label).inserted }
    }

    private func uniqueUInt32Modes(
        _ rawValues: [UInt32],
        label: (UInt32) -> String?
    ) -> [AndroidRawControlMode<UInt32>] {
        var seen = Set<String>()
        return rawValues.compactMap { raw in
            guard let label = label(raw), seen.insert(label).inserted else { return nil }
            return AndroidRawControlMode(label: label, raw: raw)
        }
    }

    private func uniqueUInt16Modes(
        _ rawValues: [UInt32],
        label: (UInt16) -> String?
    ) -> [AndroidRawControlMode<UInt16>] {
        var seen = Set<String>()
        return rawValues.compactMap { raw in
            guard let value = UInt16(exactly: raw), let label = label(value),
                seen.insert(label).inserted
            else { return nil }
            return AndroidRawControlMode(label: label, raw: value)
        }
    }

    private func uniqueUInt8Modes(
        _ rawValues: [UInt32],
        label: (UInt8) -> String?
    ) -> [AndroidRawControlMode<UInt8>] {
        var seen = Set<String>()
        return rawValues.compactMap { raw in
            guard let value = UInt8(exactly: raw), let label = label(value),
                seen.insert(label).inserted
            else { return nil }
            return AndroidRawControlMode(label: label, raw: value)
        }
    }

    private static let whiteBalanceTintGrid:
        [(
            label: String, amberBlue: Int, greenMagenta: Int
        )] = {
            WhiteBalanceTint.cellRange.flatMap { greenMagenta in
                WhiteBalanceTint.cellRange.map { amberBlue in
                    (
                        WhiteBalanceTint.label(
                            amberBlueCell: amberBlue,
                            greenMagentaCell: greenMagenta),
                        amberBlue,
                        greenMagenta
                    )
                }
            }
        }()

    /// Resolves only tint cells the active property descriptor advertises.
    /// Enumeration descriptors retain their exact cells; range descriptors
    /// constrain the shared Nikon grid by the camera's min/max/step tuple.
    private static func whiteBalanceTintModes(
        fromDescriptor descriptor: AndroidWritableDescriptorForm
    ) -> [(label: String, amberBlue: Int, greenMagenta: Int)] {
        switch descriptor {
        case .enumeration(let enumerated):
            return enumerated.compactMap { bytes in
                let value = ByteCoding.readUInt16LE(bytes, at: 0)
                guard
                    let cells = WhiteBalanceTint.cells(fromPropertyValue: value)
                else { return nil }
                return (
                    WhiteBalanceTint.label(
                        amberBlueCell: cells.amberBlue,
                        greenMagentaCell: cells.greenMagenta),
                    cells.amberBlue,
                    cells.greenMagenta
                )
            }
        case .range(let minimumBytes, let maximumBytes, let stepBytes):
            let minimum = ByteCoding.readUInt16LE(minimumBytes, at: 0)
            let maximum = ByteCoding.readUInt16LE(maximumBytes, at: 0)
            let step = ByteCoding.readUInt16LE(stepBytes, at: 0)
            guard minimum <= maximum, step > 0 else { return [] }
            return whiteBalanceTintGrid.filter { mode in
                let value = WhiteBalanceTint.propertyValue(
                    amberBlueCell: mode.amberBlue,
                    greenMagentaCell: mode.greenMagenta)
                return value >= minimum && value <= maximum
                    && (value - minimum).isMultiple(of: step)
            }
        }
    }

    /// Packages the accumulated snapshot without allowing a transient failed
    /// read to erase useful last-known camera state.
    private func androidPropertyReadback(
        result: AndroidCameraPropertyRefreshResult
    ) -> AndroidCameraPropertyReadback {
        // Every refresh path returns here, after its own follow-up reads (a codec change rebuilds
        // the screen sizes first), so the ISO lists a property read made stale land in this one.
        if androidISODescriptorsDue, result != .transportFailed, result != .mediaBusy {
            try? refreshAndroidISODescriptors()
        }
        return AndroidCameraPropertyReadback(
            result: result,
            properties: androidPropertySnapshot,
            storage: androidStorageInfo,
            storageSlots: androidStorageSlots,
            recordBlocks: androidPropertySnapshot.movieRecProhibition.map {
                NikonRecordProhibition.blocks($0, cameraName: modelName)
            },
            controls: androidControlCatalog.capabilities(
                properties: androidPropertySnapshot,
                whiteBalanceTint: androidWhiteBalanceTint,
                isScreenSizeReadbackCurrent: androidScreenSizeReadbackIsCurrent,
                usesNikonZRFallbacks: usesNikonZRFallbacks),
            pictureControlNames: androidPictureControlNames,
            moviePictureControlNames: androidMoviePictureControlNames
        )
    }

    /// Reads both menus' custom Picture Control names (`GetPicCtrlDataList`, else
    /// `GetPicCtrlData` per slot) when an event or a new connection made them stale. A body
    /// that answers neither keeps its numbered labels.
    private func refreshAndroidPictureControlNamesIfStale() {
        guard androidPictureControlNamesState.takeStale() else { return }
        androidPictureControlNames = readAndroidPictureControlNames(video: false)
        androidMoviePictureControlNames = readAndroidPictureControlNames(video: true)
    }

    private func readAndroidPictureControlNames(video: Bool) -> NikonPictureControlNames {
        let menu: UInt32 = video ? 1 : 0
        // The probed DeviceInfo operations; empty (unknown) tries the list op anyway.
        let policy = ZCameraOperationPolicy(operations: mediaTransferOperations)
        if !policy.isKnown || policy.supports(.getPicCtrlDataList),
            let result = try? transactExpectingOK(
                .getPicCtrlDataList, parameters: [0xFFFF_FFFF, menu], dataPhase: .dataIn),
            let names = NikonPictureControlNames.parseList(result.data)
        {
            return names
        }
        guard policy.supports(.getPicCtrlData) else { return NikonPictureControlNames() }
        var names: [UInt16: String] = [:]
        for item in NikonPictureControlNames.customItems {
            // p2 0 = current values; the menu parameter is optional, so photo leaves it out.
            let parameters = [UInt32(item), 0] + (video ? [menu] : [])
            guard
                let result = try? transactExpectingOK(
                    .getPicCtrlData, parameters: parameters, dataPhase: .dataIn),
                let name = NikonPictureControlNames.registrationName(inDataSet: result.data)
            else { continue }
            names[item] = name
        }
        return NikonPictureControlNames(names: names)
    }

    /// Preserves the most useful non-terminal reason while a bootstrap carries
    /// on to other supported fields. A transport failure stops that burst.
    private func mergedAndroidPropertyRefreshResult(
        _ lhs: AndroidCameraPropertyRefreshResult,
        _ rhs: AndroidCameraPropertyRefreshResult
    ) -> AndroidCameraPropertyRefreshResult {
        if lhs == .transportFailed || rhs == .transportFailed { return .transportFailed }
        if lhs == .mediaBusy || rhs == .mediaBusy { return .mediaBusy }
        if lhs == .unsupported || rhs == .unsupported { return .unsupported }
        return .accepted
    }

    /// Android keeps codec immediately before its codec-dependent frame-size value so a missed
    /// property event cannot publish a new D0A0 value with the prior codec's picker domain.
    /// Photo mode uses the portable stills poll set (selector already high-priority interleaved).
    static func androidMonitorPollOrder(
        isRecording: Bool,
        captureSelector: CameraCaptureSelector? = nil
    ) -> [PTPPropertyCode] {
        if isRecording { return PTPPropertyCode.recordingMonitorPollOrder }
        if StillCapturePolicy.prefersPhotographyChrome(selector: captureSelector) {
            return StillCapturePolicy.photoMonitorPollOrder
        }
        return androidLiveMonitorPollOrder
    }

    /// The back-to-back seed order for connect and photo↔video flips: the
    /// selector's own full monitor set.
    static func androidBootstrapPollOrder(
        captureSelector: CameraCaptureSelector? = nil
    ) -> [PTPPropertyCode] {
        androidMonitorPollOrder(isRecording: false, captureSelector: captureSelector)
    }

    /// Reads per tick while a flip's value queue drains: large enough that a
    /// few fast Kotlin polls land the whole set in ~1-2 s, small enough that
    /// live-view frames interleave between ticks.
    static let androidModeFlipBurstChunk = 8
    /// Storage reads a flip may spend before the next storage interval takes over.
    static let androidModeFlipStorageAttempts = 5

    /// The aperture enum property for the active selector: photo mode
    /// describes the STANDARD aperture property; the movie enum is not
    /// authoritative there (iOS `refreshLensApertures`). [verify-on-HW]
    static func apertureDescriptorProperty(
        captureSelector: CameraCaptureSelector?
    ) -> PTPPropertyCode {
        StillCapturePolicy.prefersPhotographyChrome(selector: captureSelector)
            ? .fNumber : .movieFNumber
    }

    /// Photo-mode option-enum sources, pinned so tests and refreshers can
    /// never drift apart: the stills speed enum, the photo WB preset enum,
    /// and the image-size string enum.
    static let stillShutterOptionsProperty: PTPPropertyCode = .stillShutterSpeed
    static let stillWhiteBalanceOptionsProperty: PTPPropertyCode = .whiteBalance
    static let stillImageSizeOptionsProperty: PTPPropertyCode = .imageSize

    /// Full live-monitor property set used for both the post-connect bootstrap
    /// burst and the steady-state round-robin. Each entry is still one PTP
    /// transaction; bootstrap just issues them back-to-back without the 1.5 s gap.
    private static let androidLiveMonitorPollOrder: [PTPPropertyCode] = {
        var pollOrder = PTPPropertyCode.liveMonitorPollOrder
        guard
            let screenSizeIndex = pollOrder.firstIndex(of: .movieRecordScreenSize),
            let fileTypeIndex = pollOrder.firstIndex(of: .movieFileType)
        else {
            return pollOrder
        }
        let fileType = pollOrder.remove(at: fileTypeIndex)
        pollOrder.insert(fileType, at: screenSizeIndex)
        return pollOrder
    }()

    // MARK: - Recording

    /// Starts movie recording to the camera card with Nikon's
    /// `StartMovieRecInCard` operation.
    ///
    /// The transaction executor serializes this with live-view frame reads,
    /// so the command runs at a safe protocol boundary rather than racing a
    /// `GetLiveViewImageEx` read on the shared command socket.
    ///
    /// A refused start reads MovieRecProhibitionCondition (`0xD0A4`) right after, while live
    /// view still runs, and keeps the decoded reason in ``lastRecordRefusal``.
    public func startRecording() throws {
        do {
            try startMovieRecordingInCard()
            setLastRecordRefusal([])
        } catch PTPIPClientSessionError.operationRejected(let operation, let response) {
            let raw = try? readProperty(.movieRecProhibitionCondition)
            setLastRecordRefusal(
                NikonRecordProhibition.startRefusal(
                    response: response,
                    prohibition: raw.flatMap {
                        $0.count >= 4 ? ByteCoding.readUInt32LE(Array($0), at: 0) : nil
                    },
                    cameraName: modelName))
            throw PTPIPClientSessionError.operationRejected(operation, response)
        }
    }

    /// `StartMovieRecInCard` under the command lifecycle lock. The body refuses to record while
    /// magnified (MovieRecProhibitionCondition bit 12), so Focus Punch exits first; a body that is
    /// still settling gets one more try.
    private func startMovieRecordingInCard() throws {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            throw PTPIPClientSessionError.mediaModeActive
        }
        focusFrameCondition.lock()
        let magnified = latestZoomWindow != nil
        latestZoomWindow = nil
        focusFrameCondition.unlock()
        guard magnified else {
            try transactExpectingOK(.startMovieRecInCard)
            return
        }
        try? writeCameraProperty(NikonFocusPunch.exitWrite)
        do {
            try transactExpectingOK(.startMovieRecInCard)
        } catch PTPIPClientSessionError.operationRejected {
            Thread.sleep(forTimeInterval: 0.3)
            try transactExpectingOK(.startMovieRecInCard)
        }
    }

    /// Why the camera refused the last record start, most actionable first; empty once a start
    /// is accepted.
    public var lastRecordRefusal: [RecordBlock] {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        return recordRefusal
    }

    private func setLastRecordRefusal(_ blocks: [RecordBlock]) {
        commandLifecycleLock.lock()
        recordRefusal = blocks
        commandLifecycleLock.unlock()
    }

    /// The body's model as DeviceInfo names it, or the discovery name before DeviceInfo.
    private var modelName: String { identity.model.isEmpty ? identity.cameraName : identity.model }

    /// Stops movie recording with Nikon's `EndMovieRec` operation.
    public func stopRecording() throws {
        focusRackRuns.requestStopCurrent()
        try performRecordingCommand(.endMovieRec)
    }

    private func performRecordingCommand(_ operation: PTPOperationCode) throws {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            throw PTPIPClientSessionError.mediaModeActive
        }
        try transactExpectingOK(operation)
    }

    // MARK: - Still capture (photography mode)

    /// Fires a still release with the media-destination capture op, to the card.
    /// Activation-style: the OK response confirms the release started; poll
    /// ``pollStillReleaseReadiness()`` between frames for completion.
    /// `preserveFocus` releases without the AF-driving step so a focus set with the dial
    /// survives the shutter (see ``StillCapturePolicy/captureSortParameter(preserveFocus:)``).
    public func initiateStillCapture(preserveFocus: Bool = false) throws {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            throw PTPIPClientSessionError.mediaModeActive
        }
        let captureSort = StillCapturePolicy.captureSortParameter(preserveFocus: preserveFocus)
        try transactExpectingOK(
            .initiateCaptureRecInMedia, parameters: [captureSort, 0x0000])
    }

    /// One `DeviceReady` poll after a still release.
    public func pollStillReleaseReadiness() throws -> StillReleaseReadiness {
        let result = try executeTransaction(.deviceReady)
        return StillCapturePolicy.releaseReadiness(result.operationResponse.responseCode)
    }

    /// Ends a bulb/time exposure or stops a running burst; frames captured so far are kept.
    public func terminateStillCapture() throws {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            throw PTPIPClientSessionError.mediaModeActive
        }
        try transactExpectingOK(.terminateCapture, parameters: [0, 0])
    }

    // MARK: - Open capture (the body's focus shift and interval timer)

    /// Whether the body advertises the open capture operations (gen-3 bodies).
    public var supportsOpenCapture: Bool {
        mediaTransferOperations.contains(PTPOperationCode.initiateOpenCaptureV.rawValue)
    }

    /// Starts the body's own focus shift or interval timer run (`InitiateOpenCaptureV`); the body
    /// shoots from its menu settings and raises `OpenCaptureComplete` when done. Twin of
    /// `NativeCameraSession.startOpenCapture`. [verify-on-HW]
    public func startOpenCapture(_ sort: NikonOpenCaptureSort) throws -> NikonOpenCaptureStart {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else { throw PTPIPClientSessionError.mediaModeActive }
        let result: PTPIPTransactionResult
        do {
            result = try executeTransaction(.initiateOpenCaptureV, parameters: [sort.rawValue])
        } catch {
            throw NikonOpenCaptureRefusal(rawResponseCode: nil)
        }
        guard result.operationResponse.responseCode == .ok else {
            throw NikonOpenCaptureRefusal(
                rawResponseCode: result.operationResponse.rawResponseCode)
        }
        return NikonOpenCaptureStart(
            sort: sort, responseParameters: result.operationResponse.parameters)
    }

    /// Stops the body's run (`TerminateOpenCaptureV`); a run that already ended
    /// (0x2018 Capture_Already_Terminated) counts as stopped.
    public func stopOpenCapture() throws {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else { throw PTPIPClientSessionError.mediaModeActive }
        let result: PTPIPTransactionResult
        do {
            result = try executeTransaction(.terminateOpenCaptureV)
        } catch {
            throw NikonOpenCaptureRefusal(rawResponseCode: nil)
        }
        let code = result.operationResponse.rawResponseCode
        guard code == PTPResponseCode.ok.rawValue || code == 0x2018 else {
            throw NikonOpenCaptureRefusal(rawResponseCode: code)
        }
    }

    /// The body's run state and its shots for `sort` (`GetOpenCaptureInfo`); nil when the body
    /// lacks the operation or does not answer.
    public func openCaptureInfo(_ sort: NikonOpenCaptureSort) -> NikonOpenCaptureInfo? {
        guard supportsOpenCapture else { return nil }
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive,
            let result = try? executeTransaction(
                .getOpenCaptureInfo, parameters: [sort.rawValue], dataPhase: .dataIn),
            result.operationResponse.responseCode == .ok
        else { return nil }
        return NikonOpenCaptureInfo(data: result.data)
    }

    /// Opens/closes the continuous-burst remote-mode bracket: host-set capture
    /// session values (the burst ceiling) only persist while remote mode is
    /// held; without it every release snaps back to a single frame. The
    /// body's dials lock for the bracket's duration, so it opens on the press
    /// and closes the moment the burst ends. Closing tolerates a refusal
    /// (release/AF may still be settling). [verify-on-HW]
    public func setStillBurstBracket(active: Bool) throws {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            throw PTPIPClientSessionError.mediaModeActive
        }
        if active {
            try transactExpectingOK(.changeCameraMode, parameters: [1])
            try writeCameraProperty(
                PTPCameraPropertyWrite(
                    property: .burstNumber, data: Data(ByteCoding.uint16LE(65535))))
        } else if !remoteModeHeld {
            try transactExpectingOK(.changeCameraMode, parameters: [0])
        }
    }

    /// True once the operator chose remote mode for this session (`holdRemoteMode`).
    public var holdsRemoteMode: Bool {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        return remoteModeHeld
    }

    /// Enters remote mode and holds it until the session closes, so the app owns the values a
    /// dial body keeps on its dials in PC camera mode (`NikonPCCameraMode`). Leaving remote mode
    /// returns every host-set value to the dial positions, so while it is held a burst bracket
    /// closing sends nothing. Throws the camera's refusal (Change_CameraMode_Failed while it
    /// releases or focuses, Access_Denied while it records) and then holds nothing. Swift twin of
    /// `NativeCameraSession.holdRemoteMode`.
    public func holdRemoteMode() throws {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            throw PTPIPClientSessionError.mediaModeActive
        }
        try transactExpectingOK(.changeCameraMode, parameters: [1])
        remoteModeHeld = true
    }

    /// The operator-facing reason a failed `applyControl` names, or nil when the camera gave no
    /// answer (a lost link or a local precondition). Access_Denied reads as the body's Control
    /// lock only when the lock readback is on, and as a dial value only on a body that keeps the
    /// refused property on its dial in PC camera mode while remote mode is not held.
    public func controlRefusal(for error: any Error) -> ControlRefusal? {
        guard case PTPIPClientSessionError.operationRejected(_, let response) = error else {
            return nil
        }
        commandLifecycleLock.lock()
        let property = lastRefusedControlProperty
        let held = remoteModeHeld
        let locked = androidPropertySnapshot.shutterLocked == true
        commandLifecycleLock.unlock()
        let shutterProperties: Set<UInt32> = [
            PTPPropertyCode.movieShutterSpeed.rawValue, PTPPropertyCode.movieShutterAngle.rawValue,
        ]
        let dialOwned =
            !held
            && property.map {
                NikonPCCameraMode.isDialOwned(
                    $0, cameraName: identity.model.isEmpty ? identity.cameraName : identity.model)
            } == true
        return ControlRefusal(
            nikonResponse: response,
            controlLockEngaged: locked && property.map(shutterProperties.contains) == true,
            dialOwned: dialOwned)
    }

    // MARK: - Android live-view configuration

    /// Applies one shared-policy preview request before the next live-view start.
    ///
    /// The two Nikon properties control only the monitor JPEG stream. They are
    /// configured through `writeCameraProperty`, which selects `SetDevicePropValue`
    /// for 2-byte codes and `SetDevicePropValueEx` for extended codes. The frame interval only changes Android's
    /// `GetLiveViewImageEx` pull cadence. No recording property is read or
    /// written here.
    @discardableResult
    public func configureLiveView(
        imageSize: UInt8,
        compression: UInt8,
        frameIntervalNanoseconds: UInt64
    ) -> Bool {
        guard
            (1...3).contains(imageSize),
            // Compression is a 6-value enum (Basic/Normal/Fine x size/quality priority). The old
            // 1...3 guard silently rejected the Fine grade, so the best live-view quality the body
            // offers could never be requested; and the top operator setting only ever reached
            // Normal.
            (0...5).contains(compression),
            // Match recording-rate cadences (e.g. 25p → 40 ms, 50p → 20 ms) while
            // still rejecting pathological intervals outside the supported envelope.
            frameIntervalNanoseconds >= Self.minimumLiveViewFrameIntervalNanoseconds,
            frameIntervalNanoseconds <= Self.maximumLiveViewFrameIntervalNanoseconds
        else { return false }

        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else { return false }

        liveViewCondition.lock()
        guard !liveViewPumpActive else {
            liveViewCondition.unlock()
            return false
        }
        configuredLiveViewFrameIntervalNanoseconds = frameIntervalNanoseconds
        liveViewCondition.unlock()

        let sizeApplied = setLiveViewByte(.liveViewImageSize, value: imageSize) == .applied
        var compressionAnswer = setLiveViewByte(.liveViewImageCompression, value: compression)
        // A Z50 takes only 0, 2 and 4: a refused quality-priority byte steps once to the same
        // grade's size-priority byte, the same rule the iOS session runs.
        if compressionAnswer == .refused,
            let fallback = LiveViewQualityBias.compressionFallback(afterRefusing: compression)
        {
            compressionAnswer = setLiveViewByte(.liveViewImageCompression, value: fallback)
        }
        return sizeApplied && compressionAnswer == .applied
    }

    private enum LiveViewByteAnswer { case applied, refused, failed }

    /// Mirrors iOS's best-effort preview property write. A body may reject an
    /// unverified compression enum, but the monitor still attempts to start
    /// with the latest safe request instead of mutating a recording setting.
    /// `refused` is the body's answer; `failed` is a link that did not carry it.
    private func setLiveViewByte(_ property: PTPPropertyCode, value: UInt8) -> LiveViewByteAnswer {
        do {
            try writeCameraProperty(PTPCameraPropertyWrite(property: property, data: Data([value])))
            return .applied
        } catch PTPIPClientSessionError.operationRejected {
            return .refused
        } catch {
            return .failed
        }
    }

    // MARK: - Camera controls

    /// Source-compatible entry for the portable shared-core control model.
    public func applyControl(_ control: PTPCameraControl, label: String) throws {
        guard let androidControl = AndroidCameraControl(control) else {
            throw PTPIPClientSessionError.operationRejected(
                .setDevicePropValue, .unknown)
        }
        try applyAndroidControl(androidControl, label: label)
    }

    /// Applies one semantic Android selection using either the shared core's
    /// established label encoder or an exact camera-advertised descriptor value.
    /// The write is not reported as accepted until bounded authoritative
    /// property readback matches every payload.
    func applyAndroidControl(_ control: AndroidCameraControl, label: String) throws {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            throw PTPIPClientSessionError.mediaModeActive
        }

        let writes = androidControlWrites(control, label: label)
        guard !writes.isEmpty else {
            throw PTPIPClientSessionError.unsupportedAndroidControl(
                String(describing: control), label)
        }
        for write in writes {
            do {
                try writeCameraProperty(write)
            } catch {
                lastRefusedControlProperty = write.property.rawValue
                throw error
            }
        }
        lastRefusedControlProperty = nil
        try confirmAndroidControlWrites(writes, control: control, label: label)
        if control == .shutterMode {
            // The ZR exposes the full value enum only for the active shutter
            // circuit. Re-describe it immediately after the confirmed switch.
            switch androidPropertySnapshot.shutterMode {
            case .angle: try? refreshAndroidShutterAngleDescriptor()
            case .speed: try? refreshAndroidShutterSpeedDescriptor()
            case nil: break
            }
        } else if control == .whiteBalance {
            // The selected preset chooses a different tune property. Rebuild
            // that capability now or fail closed until the next descriptor pass.
            try? refreshAndroidWhiteBalanceTintDescriptor()
        } else if control == .codec {
            _ = refreshAndroidScreenSizeAfterCodecChange()
        }
    }

    /// Rebuilds the codec-dependent `MovScreenSize` domain immediately after a confirmed codec
    /// write, a camera-originated property event, or a newly observed normal-poll transition.
    /// Retaining the previous descriptor would let Android show and write combinations the newly
    /// selected codec does not advertise. A failed refresh clears this one domain and withholds
    /// the active selection until a valid D0A0 readback arrives, so the UI fails closed rather
    /// than reusing stale modes.
    /// Set when a property read changed what the movie ISO list depends on.
    private var androidISODescriptorsDue = false

    /// What the body's movie ISO list depends on: codec, tone and base circuit.
    private var androidISODomain: AndroidISODomain {
        AndroidISODomain(
            fileType: androidPropertySnapshot.fileType,
            baseISO: androidPropertySnapshot.baseISO,
            tones: androidPropertySnapshot.movieTones)
    }

    private func refreshAndroidScreenSizeAfterCodecChange() -> AndroidCameraPropertyRefreshResult {
        androidScreenSizeReadbackIsCurrent = false
        do {
            try refreshAndroidScreenSizeDescriptor()
        } catch let error as PTPIPClientSessionError {
            return androidDescriptorResult(for: error)
        } catch {
            return .transportFailed
        }
        // A codec transition can make the camera choose a compatible screen size itself. Refresh
        // the active raw value too, so the current label and picker selection stay in sync.
        return refreshAndroidProperty(.movieRecordScreenSize)
    }

    private func androidControlWrites(
        _ control: AndroidCameraControl,
        label: String
    ) -> [PTPCameraPropertyWrite] {
        // When the body has advertised a non-empty write domain, refuse labels outside it
        // (keeps dual-base ISO circuits, RAW e-VR suppression, etc. honest). An *empty*
        // domain used to reject every label via `contains`; that broke capture-bar and
        // top-bar pickers that open on iOS policy ladders before descriptors land, and
        // after a failed/incomplete catalog refresh. Empty domains either fall through to
        // shared-core label encoding (iOS parity) or stay fail-closed for raw-only writes.
        let capabilityOptions = currentAndroidCapabilityOptions(for: control)
        if control.requiresCapabilityValidation {
            if capabilityOptions.isEmpty {
                if !control.allowsEncodeWithoutCapabilityDomain {
                    return []
                }
            } else if !capabilityOptions.contains(label)
                && !Self.capabilityOptionsContainRecordingLabel(capabilityOptions, label: label)
            {
                // Kelvin long-press fine-adjust (±10) lands off the dial ladder
                // (e.g. 5570K) only when the body already offers a Kelvin domain
                // (Color temp mode). Never invent Kelvin when only presets are advertised.
                let kelvinDomainOpen =
                    capabilityOptions.contains(where: WhiteBalanceKelvinPolicy.isKelvinLabel)
                    || androidControlCatalog.whiteBalanceModes.contains {
                        $0.label == "Color temp"
                    }
                    || androidControlCatalog.stillWhiteBalanceModes.contains {
                        $0.label == "Color temp"
                    }
                let isFineKelvin =
                    control == .whiteBalance
                    && WhiteBalanceKelvinPolicy.isKelvinLabel(label)
                    && kelvinDomainOpen
                // iOS always encodes MovieTVLock Locked/Unlocked without requiring both
                // values in the live enum (the body often only advertises the active state).
                let isShutterLockToggle =
                    control == .shutterLock && (label == "Locked" || label == "Unlocked")
                // Movie ISO: the capability list is a UI ladder (dual-base circuit / unified
                // steps). Auto can park outside it (e.g. 51200) and the body still accepts
                // MovieExposureIndex / MovieISOSensitivity. Rejecting here flashes a false
                // "not supported" after Auto Off (or a dual-write) already moved the body.
                // Any numeric label the shared core can encode is allowed; the body remains
                // the authority if a value is truly out of range.
                let isEncodableISO =
                    control == .iso
                    && PTPCameraPropertyWrite.isoWrite(label: label, dualBase: false) != nil
                if !isFineKelvin, !isShutterLockToggle, !isEncodableISO {
                    return []
                }
            }
        }
        switch control {
        case .iso, .isoAuto, .focusMode, .exposureCompensation, .stillExposureCompensation:
            return sharedControlWrites(control, label: label)
        case .shutter:
            if let write = shutterDescriptorWrite(label: label) {
                return [write]
            }
            // Prefer the active circuit's advertised raw when present; otherwise encode the
            // angle/speed label the same way the iOS shell does.
            return sharedControlWrites(control, label: label)
        case .iris:
            if let raw = androidControlCatalog.apertures.first(where: { $0.label == label })?.raw {
                return [
                    PTPCameraPropertyWrite(
                        property: .movieFNumber, data: Data(ByteCoding.uint16LE(raw)))
                ]
            }
            // Empty/omitted enum on ZR (allowsApertureFallback) can use shared-core
            // encoding. A completed catalog with no domain and no fallback stays closed.
            if androidControlCatalog.isComplete,
                androidControlCatalog.apertures.isEmpty,
                !androidControlCatalog.allowsApertureFallback
            {
                return []
            }
            return sharedControlWrites(control, label: label)
        case .whiteBalance:
            // Photography reuses the movie WB picker; the shared core routes the write to the
            // stills WB property family by the snapshot's selector. Prefer the photo descriptor's
            // exact preset raws when the body advertised them. [verify-on-HW]
            if StillCapturePolicy.prefersPhotographyChrome(
                selector: androidPropertySnapshot.captureSelector)
            {
                if let raw = androidControlCatalog.stillWhiteBalanceModes.first(where: {
                    $0.label == label
                })?.raw {
                    return [
                        PTPCameraPropertyWrite(
                            property: .whiteBalance, data: Data(ByteCoding.uint16LE(raw)))
                    ]
                }
                return sharedControlWrites(control, label: label)
            }
            let descriptorWrites = whiteBalanceDescriptorWrites(label: label)
            if !descriptorWrites.isEmpty { return descriptorWrites }
            return sharedControlWrites(control, label: label)
        case .focusArea:
            let writes = uint16DescriptorWrite(
                label: label,
                modes: androidControlCatalog.focusAreas,
                property: .movieFocusMeteringMode)
            return writes.isEmpty ? sharedControlWrites(control, label: label) : writes
        case .focusSubject:
            let writes = uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.focusSubjects,
                property: .movieAFSubjectDetection)
            return writes.isEmpty ? sharedControlWrites(control, label: label) : writes
        case .audioSensitivity:
            let writes = uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.audioSensitivities,
                property: .movieAudioInputSensitivity)
            return writes.isEmpty ? sharedControlWrites(control, label: label) : writes
        case .audioInput:
            let writes = uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.audioInputs,
                property: .audioInputSelection)
            return writes.isEmpty ? sharedControlWrites(control, label: label) : writes
        case .windFilter:
            let writes = uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.windFilters,
                property: .movWindNoiseReduction)
            return writes.isEmpty ? sharedControlWrites(control, label: label) : writes
        case .movieRecordSlot:
            return uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.movieRecordSlots,
                property: .movieRecordDestination)
        case .attenuator:
            let writes = uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.attenuators,
                property: .movieAttenuator)
            return writes.isEmpty ? sharedControlWrites(control, label: label) : writes
        case .audio32BitFloat:
            let writes = uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.audio32BitFloat,
                property: .movie32BitFloatAudioRecording)
            return writes.isEmpty ? sharedControlWrites(control, label: label) : writes
        case .baseISO:
            guard let codec = androidPropertySnapshot.fileType,
                ISOPickerPolicy.showsDualBaseCircuits(codec: codec)
            else { return [] }
            let modes =
                if !androidControlCatalog.baseISO.isEmpty {
                    androidControlCatalog.baseISO
                } else if usesNikonZRFallbacks {
                    AndroidNikonZRControlFallback.baseISO
                } else {
                    [] as [AndroidRawControlMode<UInt8>]
                }
            return uint8DescriptorWrite(
                label: label,
                modes: modes,
                property: .movieBaseISO)
        case .shutterMode:
            let writes = uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.shutterModes,
                property: .movieShutterMode)
            if !writes.isEmpty { return writes }
            // Known Angle/Speed labels without a descriptor yet (iOS always encodes).
            guard let mode = shutterDisplayMode(label: label) else { return [] }
            return [PTPCameraPropertyWrite.shutterMode(mode)]
        case .shutterLock:
            let writes = uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.shutterLocks,
                property: .movieTVLockSetting)
            if !writes.isEmpty { return writes }
            switch label {
            case "Locked": return [PTPCameraPropertyWrite.movieTVLock(unlocked: false)]
            case "Unlocked": return [PTPCameraPropertyWrite.movieTVLock(unlocked: true)]
            default: return []
            }
        case .whiteBalanceTint:
            return whiteBalanceTintWrite(label: label).map { [$0] } ?? []
        case .resolutionFrameRate:
            // iOS baseline: exact camera-advertised pack for the picked label only.
            return androidControlCatalog.screenSizeMode(
                for: label,
                properties: androidPropertySnapshot,
                usesNikonZRFallbacks: usesNikonZRFallbacks
            )
            .map { [PTPCameraPropertyWrite.screenSize(raw: $0.raw)] } ?? []
        case .codec:
            return androidControlCatalog.fileTypeMode(
                forCodecLabel: label,
                currentFileType: androidPropertySnapshot.fileType
            )
            .map { [PTPCameraPropertyWrite.fileType(raw: $0.raw)] } ?? []
        case .vibrationReduction:
            let writes = uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.vibrationReduction,
                property: .movieVibrationReduction)
            if !writes.isEmpty { return writes }
            return PTPCameraPropertyWrite.vibrationReduction(label: label).map { [$0] } ?? []
        case .electronicVR:
            return uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.electronicVR,
                property: .electronicVR)
        case .focusPunch:
            return NikonFocusPunch.step(label: label, in: androidControlCatalog.focusPunchSteps)
                .map { [NikonFocusPunch.write($0)] } ?? []
        case .hiResZoom:
            return uint8DescriptorWrite(
                label: label,
                modes: androidControlCatalog.hiResZoom,
                property: .hiResZoom)
        case .movieTone:
            guard
                let raw = PTPCameraPropertyDecoders.fileTypeMode(
                    forFileType: androidPropertySnapshot.fileType,
                    in: androidControlCatalog.fileTypes)?.raw,
                let tone = NikonMovieTone(rawValue: label),
                let write = NikonMovieToneCapability.write(tone, forFileType: raw)
            else { return [] }
            return [write]
        case .exposureMode:
            return sharedControlWrites(control, label: label)
        case .movieAFSpeed, .movieAFSpeedApply, .movieAFTrackingSensitivity:
            // Fixed spec ladders on every Z body. The body refuses them during a take; the
            // shells lock these pickers then (`NikonMovieAutofocus.isWritable`).
            return sharedControlWrites(control, label: label)
        case .recordTimecode, .timecodeCountUp, .timecodeDropFrame, .timecodeOrigin:
            // Fixed spec choices; the body refuses them during a take and (all but recording
            // timecode itself) while recording timecode is off. The shells lock those pickers
            // (`NikonTimecodeSettings.lockedReason`).
            return sharedControlWrites(control, label: label)
        case .stillShutter:
            // Prefer the exact camera-advertised raw for the label (the stills
            // enum narrows by program/flash state); shared fraction-packing
            // covers the ladder fallback.
            if let raw = androidControlCatalog.stillShutterSpeeds.first(where: {
                $0.label == label
            })?.raw {
                return [
                    PTPCameraPropertyWrite(
                        property: .stillShutterSpeed, data: Data(ByteCoding.uint32LE(raw)))
                ]
            }
            return sharedControlWrites(control, label: label)
        case .stillISOAuto:
            // Stills Auto ISO toggle; iOS's raw one-byte property write.
            switch label {
            case "On", "ON":
                return [
                    PTPCameraPropertyWrite(property: .stillISOAutoControl, data: Data([1]))
                ]
            case "Off", "OFF":
                return [
                    PTPCameraPropertyWrite(property: .stillISOAutoControl, data: Data([0]))
                ]
            default:
                return []
            }
        case .stillImageArea:
            // Photo sensor crop; the raw area byte, exactly like iOS's
            // `setStillImageArea` safe-point write.
            guard let area = StillImageArea.area(forLabel: label) else { return [] }
            return [
                PTPCameraPropertyWrite(property: .captureAreaCrop, data: Data([area.rawValue]))
            ]
        case .stillISO, .stillIris, .stillDrive, .stillFocusMode, .stillFocusArea,
            .stillFocusSubject, .stillMeter, .stillImageSize, .stillQuality,
            .stillRawCompression, .stillUserModeProgram, .stillPictureControl:
            // Stills writes ride the shared-core label encoders (the same
            // byte policy iOS queues); the body stays the final authority. A named custom
            // Picture Control writes as its slot.
            let encoded =
                control == .stillPictureControl ? androidPictureControlNames.numbered(label) : label
            return sharedControlWrites(control, label: encoded)
        }
    }

    /// Label → shared-core property write(s). Used for iOS-parity encode when the Android
    /// descriptor catalog has not yet advertised an exact raw value for the selection.
    private func sharedControlWrites(
        _ control: AndroidCameraControl,
        label: String
    ) -> [PTPCameraPropertyWrite] {
        guard let sharedControl = control.sharedControl else { return [] }
        return PTPCameraPropertyWrite.requests(
            control: sharedControl,
            label: label,
            snapshot: androidPropertySnapshot)
    }

    private func shutterDisplayMode(label: String) -> ShutterDisplayMode? {
        switch label {
        case "Angle": .angle
        case "Speed": .speed
        default: nil
        }
    }

    /// Strips ZR crop prefixes and normalizes middle-dot spacing for mode matching.
    fileprivate static func bareRecordingModeLabel(_ label: String) -> String {
        NikonZRRawCropPresentation.bareLabel(label)
    }

    /// True when `label` matches a capability option exactly or as a bare recording-mode form
    /// (`6K · 25p` ↔ `[FX] 6K · 25p`). Used so top-bar REC writes are not rejected by the
    /// exact-string capability gate before the raw screen-size match runs.
    fileprivate static func capabilityOptionsContainRecordingLabel(
        _ options: [String],
        label: String
    ) -> Bool {
        let bare = bareRecordingModeLabel(label)
        guard !bare.isEmpty else { return false }
        return options.contains { bareRecordingModeLabel($0) == bare }
    }

    private func currentAndroidCapabilityOptions(for control: AndroidCameraControl) -> [String] {
        let capabilities = androidControlCatalog.capabilities(
            properties: androidPropertySnapshot,
            whiteBalanceTint: androidWhiteBalanceTint,
            isScreenSizeReadbackCurrent: androidScreenSizeReadbackIsCurrent,
            usesNikonZRFallbacks: usesNikonZRFallbacks)
        return switch control {
        case .iso: capabilities.isoValues
        case .isoAuto: ["ON", "OFF"]
        case .shutter: capabilities.shutterValues
        case .iris: capabilities.irisValues
        case .whiteBalance: capabilities.whiteBalanceValues
        case .focusMode: capabilities.focusModes
        case .focusArea: capabilities.focusAreas
        case .focusSubject: capabilities.focusSubjects
        case .audioSensitivity: capabilities.audioSensitivities
        case .audioInput: capabilities.audioInputs
        case .windFilter: capabilities.windFilters
        case .attenuator: capabilities.attenuators
        case .audio32BitFloat: capabilities.audio32BitFloat
        case .movieRecordSlot: capabilities.movieRecordSlots
        case .baseISO: capabilities.baseISO
        case .shutterMode: capabilities.shutterModes
        case .shutterLock: capabilities.shutterLocks
        case .whiteBalanceTint: capabilities.whiteBalanceTints
        case .resolutionFrameRate: capabilities.resolutionFrameRates
        // A codec write is legitimately named two ways: the drum row, and; when the core
        // collapsed a two-depth family into one row; the depth button's own advertised label.
        // Both resolve to exactly one advertised value, so both belong in the write domain.
        case .codec: androidControlCatalog.codecWriteLabels
        case .vibrationReduction: capabilities.vibrationReduction
        case .electronicVR: capabilities.electronicVR
        case .hiResZoom: capabilities.hiResZoom
        case .movieTone: capabilities.movieToneEditable ? capabilities.movieTones : []
        case .movieAFSpeed: NikonMovieAutofocus.speedOptions
        case .movieAFSpeedApply: NikonMovieAutofocus.applyOptions
        case .movieAFTrackingSensitivity: NikonMovieAutofocus.trackingSensitivityOptions
        case .focusPunch: capabilities.focusPunchSteps
        case .recordTimecode: NikonTimecodeSettings.recordingOptions
        case .timecodeCountUp: NikonTimecodeSettings.countUpOptions
        case .timecodeDropFrame: NikonTimecodeSettings.dropFrameOptions
        case .timecodeOrigin:
            NikonTimecodeSettings.originOptions(current: androidPropertySnapshot.timecode.origin)
        case .exposureMode, .exposureCompensation: []
        case .stillExposureCompensation, .stillISO, .stillISOAuto, .stillShutter, .stillIris, .stillDrive,
            .stillFocusMode, .stillFocusArea, .stillFocusSubject, .stillMeter,
            .stillImageArea, .stillImageSize, .stillQuality, .stillRawCompression,
            .stillUserModeProgram, .stillPictureControl:
            // Stills controls skip capability validation (`isStillControl`).
            []
        }
    }

    private func shutterDescriptorWrite(label: String) -> PTPCameraPropertyWrite? {
        let property: PTPPropertyCode
        let modes: [AndroidRawControlMode<UInt32>]
        switch androidPropertySnapshot.shutterMode {
        case .angle:
            property = .movieShutterAngle
            modes = androidControlCatalog.shutterAngles
        case .speed:
            property = .movieShutterSpeed
            modes = androidControlCatalog.shutterSpeeds
        case nil:
            return nil
        }
        guard let raw = modes.first(where: { $0.label == label })?.raw else { return nil }
        return PTPCameraPropertyWrite(property: property, data: Data(ByteCoding.uint32LE(raw)))
    }

    private func uint8DescriptorWrite(
        label: String,
        modes: [AndroidRawControlMode<UInt8>],
        property: PTPPropertyCode
    ) -> [PTPCameraPropertyWrite] {
        guard let raw = modes.first(where: { $0.label == label })?.raw else { return [] }
        return [PTPCameraPropertyWrite(property: property, data: Data([raw]))]
    }

    private func uint16DescriptorWrite(
        label: String,
        modes: [AndroidRawControlMode<UInt16>],
        property: PTPPropertyCode
    ) -> [PTPCameraPropertyWrite] {
        guard let raw = modes.first(where: { $0.label == label })?.raw else { return [] }
        return [
            PTPCameraPropertyWrite(property: property, data: Data(ByteCoding.uint16LE(raw)))
        ]
    }

    private func whiteBalanceDescriptorWrites(label: String) -> [PTPCameraPropertyWrite] {
        // Accept any Kelvin in the documented 2500–10000 range (dial steps *and*
        // long-press ±10 fine-adjust values such as 5570K that are not on the
        // discrete dial ladder). Catalog membership alone would reject fine-tune.
        if let kelvin = WhiteBalanceKelvinPolicy.kelvin(from: label),
            let mode = androidControlCatalog.whiteBalanceModes.first(where: {
                $0.label == "Color temp"
            })?.raw
        {
            return [
                PTPCameraPropertyWrite(
                    property: .movieWhiteBalance, data: Data(ByteCoding.uint16LE(mode))),
                PTPCameraPropertyWrite(
                    property: .movieWBColorTemp,
                    data: Data(ByteCoding.uint16LE(UInt16(kelvin)))),
            ]
        }
        return uint16DescriptorWrite(
            label: label,
            modes: androidControlCatalog.whiteBalanceModes,
            property: .movieWhiteBalance)
    }

    private func whiteBalanceTintWrite(label: String) -> PTPCameraPropertyWrite? {
        guard let mode = androidPropertySnapshot.wbMode,
            let tint = androidControlCatalog.whiteBalanceTints.first(where: { $0.label == label })
        else { return nil }
        return WhiteBalanceTint.write(
            wbModeLabel: mode,
            amberBlueCell: tint.amberBlue,
            greenMagentaCell: tint.greenMagenta,
            // Photo mode writes the stills tune property for the active WB mode.
            photography: StillCapturePolicy.prefersPhotographyChrome(
                selector: androidPropertySnapshot.captureSelector))
    }

    private func confirmAndroidControlWrites(
        _ writes: [PTPCameraPropertyWrite],
        control: AndroidCameraControl,
        label: String,
        maxAttempts: Int? = nil
    ) throws {
        // Focus-family writes settle slower under live view (body often mirrors
        // after a few frames). Keep other drums snappy (6 × 40 ms).
        let isFocusFamily =
            control == .focusMode || control == .focusArea || control == .focusSubject
        let attempts = maxAttempts ?? (isFocusFamily ? 12 : 6)
        let sleepSeconds = isFocusFamily ? 0.08 : 0.04
        for attempt in 1...attempts {
            var allMatch = true
            for write in writes {
                let readback = try readProperty(write.property)
                androidPropertySnapshot = androidPropertySnapshot.applying(
                    property: write.property, data: readback)
                if !Self.propertyWriteMatchesReadback(write: write, readback: readback) {
                    allMatch = false
                }
            }
            if allMatch {
                if control == .whiteBalanceTint { androidWhiteBalanceTint = label }
                return
            }
            if attempt < attempts { Thread.sleep(forTimeInterval: sleepSeconds) }
        }
        throw PTPIPClientSessionError.controlReadbackMismatch(
            String(describing: control), label)
    }

    /// True when a property write is confirmed by readback.
    /// - `MovScreenSize`: decoded width/height/fps (camera may rewrite low packing bits).
    /// - `MovieFocusMode`: decoded label (MF raw 3 lens-ring and 4 menu are equivalent).
    /// - Movie ISO family: UINT32 value (payload may be padded beyond 4 bytes).
    /// - Other properties: byte-exact.
    static func propertyWriteMatchesReadback(
        write: PTPCameraPropertyWrite,
        readback: Data
    ) -> Bool {
        if write.property == .movieRecordScreenSize,
            write.data.count >= 8,
            readback.count >= 8
        {
            let written = ByteCoding.readUInt64LE([UInt8](write.data), at: 0)
            let live = ByteCoding.readUInt64LE([UInt8](readback), at: 0)
            let w = PTPCameraPropertyDecoders.screenSize(written)
            let r = PTPCameraPropertyDecoders.screenSize(live)
            return w.width == r.width && w.height == r.height && w.fps == r.fps
        }
        if write.property == .movieFocusMode,
            let written = write.data.first,
            let live = readback.first
        {
            // Label match: MF (3/4) and AF labels compare as decoded strings.
            return PTPCameraPropertyDecoders.movieFocusMode(written)
                == PTPCameraPropertyDecoders.movieFocusMode(live)
        }
        // Effective / dual-base / exposure-index / stills ISO; compare the UINT32, not raw length.
        if write.property == .movieExposureIndex
            || write.property == .movieISOSensitivity
            || write.property == .isoControlSensitivity
            || write.property == .exposureIndexEx,
            write.data.count >= 4,
            readback.count >= 4
        {
            let written = ByteCoding.readUInt32LE([UInt8](write.data), at: 0)
            let live = ByteCoding.readUInt32LE([UInt8](readback), at: 0)
            return written == live
        }
        return readback == write.data
    }

    /// Writes one shared-core-encoded camera property using the operation the
    /// Nikon body expects for that property width. Standard 16-bit `0xDxxx`
    /// properties must use `SetDevicePropValue` (0x1016); only 32-bit extended
    /// `0x0001_Dxxx` properties use Nikon's `SetDevicePropValueEx` (0x943C).
    /// Reads the body's clock at bootstrap and STAGES a correction; the twin of the iOS shell's
    /// `stageClockSyncIfDrifted`, with the same reason to defer: the record state is only
    /// authoritative once the shell has seen a frame header, and a session opened against an
    /// already-recording body must never step the clock mid-take. Refusals are logged nowhere
    /// (this layer has no logger seam for it) and simply retried next connect.
    private func stageAndroidClockSyncIfDrifted() {
        androidClockSyncStaged = false
        guard let payload = try? readProperty(.dateTime) else { return }
        if case .write = CameraClockSync.decide(
            cameraPayload: payload,
            phoneNow: CameraClockSync.phoneNow(),
            isRecording: false)
        {
            androidClockSyncStaged = true
        }
    }

    /// Consumes a staged clock correction on the first poll tick. One shot either way: a
    /// recording body keeps its clock for the whole session, and the payload is re-encoded here
    /// so the deferred write does not set the clock slow by the bootstrap-to-poll gap.
    private func consumeAndroidStagedClockSync(isRecording: Bool) {
        guard androidClockSyncStaged else { return }
        androidClockSyncStaged = false
        guard !isRecording else { return }
        try? writeCameraProperty(
            PTPCameraPropertyWrite(
                property: .dateTime,
                data: CameraClockSync.encode(CameraClockSync.phoneNow())))
    }

    /// A slot property's scalar descriptor at whichever width the body reports; nil when the
    /// body rejects or lacks it.
    private func slotDescriptor(_ property: PTPPropertyCode) -> NikonScalarPropertyDescriptor? {
        guard let data = try? readPropertyDescriptor(property) else { return nil }
        for width in [1, 2] {
            if let descriptor = NikonScalarPropertyDescriptor.parse(
                data, property: property.rawValue, valueByteCount: width)
            {
                return descriptor
            }
        }
        return nil
    }

    private func writeCameraProperty(_ write: PTPCameraPropertyWrite) throws {
        let operation: PTPOperationCode =
            write.property.rawValue <= UInt32(UInt16.max)
            ? .setDevicePropValue
            : .setDevicePropValueEx
        try transactExpectingOK(
            operation,
            parameters: [write.property.rawValue],
            dataPhase: .dataOut,
            dataOut: write.data)
    }

    // MARK: - Manual focus drive (focus-by-wire)

    /// One manual-focus drive outcome, classified from the activation + readiness poll.
    public enum MFDriveOutcome: Equatable, Sendable {
        case complete
        case endOfTravel
        case stepTooSmall
        case refused(PTPResponseCode)
    }

    /// Drives manual focus by `pulses` toward near or infinity; an activation
    /// command whose completion is confirmed by the readiness poll (busy while
    /// the lens moves). End-of-travel and amount-too-small are outcomes, not
    /// errors; a lens the body cannot drive (mechanical ring) refuses with an
    /// invalid-status class answer. There is no absolute position readout;
    /// the control is relative, like a follow-focus ring. [verify-on-HW]
    public func mfDrive(towardNear: Bool, pulses: UInt32) -> MFDriveOutcome {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else { return .refused(.deviceBusy) }
        let clamped = min(max(pulses, 1), 32767)
        guard
            let start = try? executeTransaction(
                .mfDrive, parameters: [towardNear ? 1 : 2, clamped])
        else { return .refused(.deviceBusy) }
        guard start.operationResponse.responseCode == .ok else {
            return .refused(start.operationResponse.responseCode)
        }
        // Bounded by `MFDriveChannelBudget`. Exhausting the ceiling used to return `.complete`
        // while the lens was still moving, so `changeAfArea` (same lock) answered busy until a
        // half-press. Abort the body-side drive and refuse so the next command is not blocked.
        for _ in 0..<MFDriveChannelBudget.readinessPollLimit {
            guard let ready = try? executeTransaction(.deviceReady) else {
                return .refused(.deviceBusy)
            }
            switch ready.operationResponse.responseCode {
            case .ok: return .complete
            case .deviceBusy:
                Thread.sleep(forTimeInterval: MFDriveChannelBudget.readinessPollIntervalSeconds)
            case .mfDriveStepEnd: return .endOfTravel
            case .mfDriveStepInsufficiency: return .stepTooSmall
            case let other: return .refused(other)
            }
        }
        // Abort, then read the result back: a drive nobody reads to completion leaves the body
        // answering busy to `ChangeAfArea` until a half-press (ZT-02).
        _ = try? executeTransaction(.afDriveCancel)
        settleDeviceReady()
        return .refused(.deviceBusy)
    }

    /// Starts the power zoom toward `direction` at a menu `speed`, or stops it when `direction` is
    /// nil (`PowerZoomDrive` 0x9464). OK only says a PZ lens is mounted; `FocalLength` shows the
    /// motion. A refusal throws `operationRejected`. [verify-on-HW]
    public func powerZoom(_ direction: NikonPowerZoomDirection?, speed: Int) throws {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            throw PTPIPClientSessionError.mediaModeActive
        }
        let result = try executeTransaction(
            .powerZoomDrive, parameters: NikonPowerZoom.parameters(direction, speed: speed))
        guard result.operationResponse.responseCode == .ok else {
            throw PTPIPClientSessionError.operationRejected(
                .powerZoomDrive, result.operationResponse.responseCode)
        }
    }

    /// Cancels the current prepared run before any command lock is acquired.
    public func requestActiveFocusRackStop() {
        focusRackRuns.requestStopCurrent()
    }

    /// Binds a portable controller to this session without exposing its blocking transport.
    /// The supplied authority must also verify the native registry's captured owner.
    public func focusRackAccess(
        isAdmitted: @escaping @Sendable () -> Bool
    ) -> NikonFocusRackAccess {
        focusRackAccess(cadence: .standard, isAdmitted: isAdmitted)
    }

    /// Captures an immutable, opt-in rack cadence on the existing serial camera path.
    public func focusRackAccess(
        cadence: NikonFocusRackCadence, isAdmitted: @escaping @Sendable () -> Bool
    ) -> NikonFocusRackAccess {
        let queue = DispatchQueue(label: "opencine.focus-rack")
        return NikonFocusRackAccess(
            isCurrent: isAdmitted,
            prepareRun: { isAdmitted() && self.focusRackRuns.prepare(runID: $0) },
            requestStop: { self.focusRackRuns.requestStop(runID: $0) },
            driveChunk: { runID, towardNear, pulses in
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        queue.async {
                            continuation.resume(
                                returning: self.focusRackDrive(
                                    runID: runID, towardNear: towardNear, pulses: pulses,
                                    isAdmitted: isAdmitted, cadence: cadence))
                        }
                    }
                } onCancel: {
                    self.focusRackRuns.requestStop(runID: runID)
                }
            },
            refreshSafety: {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async {
                        do {
                            continuation.resume(
                                returning: try self.readFocusRackSafety(
                                    isAdmitted: isAdmitted))
                        } catch { continuation.resume(throwing: error) }
                    }
                }
            })
    }

    private func readFocusRackSafety(
        isAdmitted: @escaping @Sendable () -> Bool
    ) throws -> NikonFocusRackSafetySnapshot {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive, isAdmitted() else {
            throw NikonFocusRackAccessError.authorityExpired
        }
        let startedAt = Self.monotonicNanoseconds()
        var fresh = PTPCameraPropertySnapshot()
        for (property, minimumBytes) in NikonFocusRackSafetySnapshot.properties {
            let operation: PTPOperationCode =
                property.rawValue <= UInt32(UInt16.max)
                ? .getDevicePropValue : .getDevicePropValueEx
            let result = try executeTransaction(
                operation, parameters: [property.rawValue], dataPhase: .dataIn,
                focusRackAuthority: isAdmitted)
            guard result.operationResponse.responseCode == .ok,
                result.data.count >= minimumBytes,
                Self.monotonicNanoseconds() - startedAt <= 2_000_000_000
            else { throw NikonFocusRackAccessError.safetyUnavailable }
            fresh = fresh.applying(property: property, data: result.data)
        }
        let ready = try executeTransaction(.deviceReady, focusRackAuthority: isAdmitted)
        guard ready.operationResponse.responseCode == .ok, isAdmitted(),
            Self.monotonicNanoseconds() - startedAt <= 2_000_000_000
        else { throw NikonFocusRackAccessError.safetyUnavailable }
        let safety = try NikonFocusRackSafetySnapshot(reported: fresh)
        return safety
    }

    private func focusRackDrive(
        runID: Int64, towardNear: Bool, pulses: UInt32,
        isAdmitted: @escaping @Sendable () -> Bool,
        cadence: NikonFocusRackCadence
    ) -> NikonFocusRackDriveOutcome {
        guard let cancellation = focusRackRuns.receipt(runID: runID) else {
            return .cancelledBeforeActivation
        }
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            return .activationRejected(PTPResponseCode.deviceBusy.rawValue)
        }
        var machine = NikonFocusRackDriveMachine(cadence: cadence)
        while true {
            switch machine.next(stopRequested: cancellation.isStopRequested || !isAdmitted()) {
            case .finished(let outcome): return outcome
            case .wait(let seconds):
                Thread.sleep(forTimeInterval: seconds)
            case .activate:
                do {
                    let response = try executeTransaction(
                        .mfDrive, parameters: [towardNear ? 1 : 2, min(max(pulses, 1), 32767)],
                        focusRackCancellation: cancellation, focusRackAuthority: isAdmitted)
                    machine.received(
                        response.operationResponse.responseCode,
                        rawResponseCode: response.operationResponse.rawResponseCode)
                } catch NativeCameraSessionError.commandAuthorityExpired {
                    return .cancelledBeforeActivation
                } catch { machine.transportFailed() }
            case .poll:
                do {
                    let response = try executeTransaction(.deviceReady)
                    machine.received(
                        response.operationResponse.responseCode,
                        rawResponseCode: response.operationResponse.rawResponseCode)
                } catch { machine.transportFailed() }
            case .cancel:
                do {
                    let response = try executeTransaction(.afDriveCancel)
                    machine.received(
                        response.operationResponse.responseCode,
                        rawResponseCode: response.operationResponse.rawResponseCode)
                } catch { machine.transportFailed() }
            }
        }
    }

    /// Polls `DeviceReady` while the body answers busy, within `MFDriveChannelBudget`, so
    /// the next command is not refused for a drive result nobody read. Caller holds
    /// `commandLifecycleLock`. [verify-on-HW]
    private func settleDeviceReady() {
        for _ in 0..<MFDriveChannelBudget.settlePollLimit {
            guard let ready = try? executeTransaction(.deviceReady),
                ready.operationResponse.responseCode == .deviceBusy
            else { return }
            Thread.sleep(forTimeInterval: MFDriveChannelBudget.readinessPollIntervalSeconds)
        }
    }

    // MARK: - Autofocus area

    /// Moves the live-view AF area through Nikon `ChangeAfArea` while keeping
    /// coordinates semantic at the JNI boundary. The operation carries exactly
    /// two UINT32 parameters and no host-to-camera payload. `style` is the operator's touch
    /// focus setting, which decides whether the tap also drives autofocus.
    public func changeAfArea(x: UInt32, y: UInt32, style: NikonTouchFocusStyle = .auto) throws {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            throw PTPIPClientSessionError.mediaModeActive
        }
        // While magnified, the point is on the magnified picture: map it back to the frame.
        focusFrameCondition.lock()
        let window = latestZoomWindow
        focusFrameCondition.unlock()
        let point = window.map { $0.wholePoint(x: Int(x), y: Int(y)) }
        let wholeX = point.map { UInt32($0.x) } ?? x
        let wholeY = point.map { UInt32($0.y) } ?? y
        // A body mid-AF/mid-release answers busy for a beat; bounded retries
        // before giving up, like iOS servicing taps at tolerant safe points.
        for attempt in 0..<4 {
            do {
                try changeAfAreaTransaction(x: wholeX, y: wholeY)
                break
            } catch let error as PTPIPClientSessionError {
                guard attempt < 3,
                    case .operationRejected(_, .deviceBusy) = error
                else { throw error }
                // Busy is often a drive whose end nobody has read back yet (ZT-02).
                // One read-back suffices; repeating it on every retry holds
                // commandLifecycleLock about 1 s per attempt on a body busy for other reasons.
                if attempt == 0 { settleDeviceReady() }
                Thread.sleep(forTimeInterval: 0.12)
            }
        }
        // Moving the point alone never focuses; drive AF like a half-press, with
        // a short DeviceReady drain so the body isn't left mid-drive. Subject
        // tracking latches through the same area change. Out-of-focus or a
        // still-busy timeout stays silent; the AF box state in the header tells
        // the story.
        //
        // This used to key on photography alone, on the assumption that video
        // always runs continuous AF. A video AF-S body has no such loop, so the
        // tap moved the box and focused nothing; #272, where AF-F "worked" only
        // because the camera's own loop chased the box. The policy keys on the
        // ACTIVE side's focus mode: the stills mode (AF-S) driving this decision
        // in video mode is how a tap fired a one-shot drive against a body
        // running AF-F. [verify-on-HW]
        let photography = StillCapturePolicy.prefersPhotographyChrome(
            selector: androidPropertySnapshot.captureSelector)
        if StillCapturePolicy.focusPointNeedsAutofocusDrive(
            focusMode: androidPropertySnapshot.activeFocusMode(photography: photography),
            photography: photography, style: style)
        {
            _ = try? transactExpectingOK(.afDrive)
            for _ in 0..<4 {
                guard let result = try? executeTransaction(.deviceReady),
                    case .inProgress = StillCapturePolicy.releaseReadiness(
                        result.operationResponse.responseCode)
                else { break }
                Thread.sleep(forTimeInterval: 0.12)
            }
        }
    }

    /// Recentres the AF area using only current camera-owned focus dimensions,
    /// live-view tracking state, and freshly read focus properties.
    ///
    /// Subject-tracking release mirrors the iOS sequence and shared policies:
    /// release, optionally suspend/demote, wait 3...15 new headers, recenter,
    /// release again, then restore only unchanged interim settings. It never
    /// sends `StartTracking`.
    public func resetFocusPoint() throws {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else {
            throw PTPIPClientSessionError.mediaModeActive
        }
        guard liveViewIsActive(), let initialFrame = authoritativeFocusFrame(),
            let initialFocus = initialFrame.focus,
            initialFocus.coordinateWidth > 0, initialFocus.coordinateHeight > 0,
            !initialFocus.boxes.isEmpty
        else {
            throw PTPIPClientSessionError.focusStateUnavailable
        }

        let savedProperties = try refreshAuthoritativeFocusProperties()
        guard let savedFocusMode = savedProperties.focusMode,
            let savedFocusArea = savedProperties.focusArea,
            let savedFocusSubject = savedProperties.focusSubject,
            PTPCameraPropertyDecoders.movieFocusModeCode(for: savedFocusMode) != nil,
            PTPCameraPropertyDecoders.movieFocusAreaCode(for: savedFocusArea) != nil,
            PTPCameraPropertyDecoders.movieAFSubjectCode(for: savedFocusSubject) != nil
        else {
            throw PTPIPClientSessionError.focusStateUnavailable
        }
        let centerX = UInt32(initialFocus.coordinateWidth / 2)
        let centerY = UInt32(initialFocus.coordinateHeight / 2)
        let shouldRelease =
            FocusResetReleasePolicy.isTrackingIndicatedOnHeader(initialFocus)
            || initialFocus.subjectDetectionActive
            || initialFocus.selectedBoxIndex != nil
            || initialFocus.boxes.count > 1
            || PTPCameraPropertyDecoders.isSubjectTrackingArea(savedFocusArea)
            || savedFocusSubject != "Off"
            || savedFocusMode == "AF-F"

        guard shouldRelease else {
            try changeAfAreaTransaction(x: centerX, y: centerY)
            return
        }

        let shouldDemote = FocusResetReleasePolicy.shouldDemoteSubjectArea(
            focusArea: savedFocusArea, liveViewFocus: initialFocus)
        let shouldSuspend = FocusResetReleasePolicy.shouldSuspendSubjectDetection(
            focusSubject: savedFocusSubject, liveViewFocus: initialFocus)

        try transactExpectingOK(.endTracking)
        _ = try? waitForDeviceReady()
        _ = try? transactExpectingOK(.afDriveCancel)
        _ = try? waitForDeviceReady()

        var suspended = false
        if shouldSuspend {
            if (try? applyFocusProperty(
                .focusSubject,
                label: FocusResetRestorePolicy.interimFocusSubject)) != nil
            {
                suspended = true
            }
            _ = try? waitForDeviceReady()
        }
        var demoted = false
        if shouldDemote {
            if (try? applyFocusProperty(
                .focusArea,
                label: FocusResetRestorePolicy.interimFocusArea)) != nil
            {
                demoted = true
            }
            _ = try? waitForDeviceReady()
        }

        guard let releaseFrame = authoritativeFocusFrame() else {
            throw PTPIPClientSessionError.focusStateUnavailable
        }
        _ = try waitForTrackingRelease(
            after: releaseFrame.generation,
            coordinateWidth: initialFocus.coordinateWidth,
            coordinateHeight: initialFocus.coordinateHeight)
        try changeAfAreaTransaction(x: centerX, y: centerY)
        _ = try? waitForDeviceReady()

        // ChangeAfArea can re-latch target tracking on ZR hardware. Repeat the
        // release pair before any guarded mode restoration.
        _ = try? transactExpectingOK(.endTracking)
        _ = try? transactExpectingOK(.afDriveCancel)
        _ = try? waitForDeviceReady()

        let currentProperties = try refreshAuthoritativeFocusProperties()
        let currentMode = currentProperties.focusMode
        if let currentArea = currentProperties.focusArea,
            FocusResetRestorePolicy.shouldRestoreFocusArea(
                demoted: demoted,
                currentFocusArea: currentArea,
                savedFocusArea: savedFocusArea,
                focusMode: currentMode)
        {
            _ = try? applyFocusProperty(.focusArea, label: savedFocusArea)
            _ = try? waitForDeviceReady()
        }

        let propertiesAfterAreaRestore = try refreshAuthoritativeFocusProperties()
        if let currentSubject = propertiesAfterAreaRestore.focusSubject,
            FocusResetRestorePolicy.shouldRestoreSubjectDetection(
                suspended: suspended,
                currentFocusSubject: currentSubject,
                savedFocusSubject: savedFocusSubject,
                focusMode: propertiesAfterAreaRestore.focusMode)
        {
            _ = try? applyFocusProperty(.focusSubject, label: savedFocusSubject)
            _ = try? waitForDeviceReady()
        }
    }

    private struct AuthoritativeFocusFrame {
        let focus: PTPLiveViewFocusInfo?
        let generation: UInt64
    }

    private func changeAfAreaTransaction(x: UInt32, y: UInt32) throws {
        try transactExpectingOK(
            .changeAfArea,
            parameters: [x, y],
            dataPhase: .noDataOrDataIn,
            dataOut: nil)
    }

    private func applyFocusProperty(_ control: PTPCameraControl, label: String) throws {
        guard let write = PTPCameraPropertyWrite.request(control: control, label: label) else {
            throw PTPIPClientSessionError.unsupportedControl(control, label)
        }
        try writeCameraProperty(write)
        androidPropertySnapshot = androidPropertySnapshot.applying(
            property: write.property, data: write.data)
    }

    /// Re-reads every reset-sensitive setting so restoration never uses a UI
    /// default or an old polling label.
    private func refreshAuthoritativeFocusProperties() throws -> PTPCameraPropertySnapshot {
        var focusSnapshot = PTPCameraPropertySnapshot()
        var updatedAndroidSnapshot = androidPropertySnapshot
        for property in [
            PTPPropertyCode.movieFocusMode,
            .movieFocusMeteringMode,
            .movieAFSubjectDetection,
        ] {
            let data: Data
            do {
                data = try readProperty(property)
            } catch let error as PTPIPClientSessionError {
                switch error {
                case .operationRejected, .unsupportedProperty:
                    throw PTPIPClientSessionError.focusStateUnavailable
                default:
                    throw error
                }
            }
            focusSnapshot = focusSnapshot.applying(property: property, data: data)
            updatedAndroidSnapshot = updatedAndroidSnapshot.applying(
                property: property, data: data)
        }
        guard focusSnapshot.focusMode != nil,
            focusSnapshot.focusArea != nil,
            focusSnapshot.focusSubject != nil
        else {
            throw PTPIPClientSessionError.focusStateUnavailable
        }
        androidPropertySnapshot = updatedAndroidSnapshot
        return focusSnapshot
    }

    private func liveViewIsActive() -> Bool {
        liveViewCondition.lock()
        defer { liveViewCondition.unlock() }
        return liveViewPumpActive && !liveViewStopRequested
    }

    private func authoritativeFocusFrame() -> AuthoritativeFocusFrame? {
        focusFrameCondition.lock()
        defer { focusFrameCondition.unlock() }
        guard focusFrameGeneration > 0 else { return nil }
        return AuthoritativeFocusFrame(
            focus: latestLiveViewFocus, generation: focusFrameGeneration)
    }

    private func waitForTrackingRelease(
        after initialGeneration: UInt64,
        coordinateWidth: Int,
        coordinateHeight: Int
    ) throws -> AuthoritativeFocusFrame {
        var generation = initialGeneration
        var framesSinceRelease = 0
        let deadline = Date().addingTimeInterval(commandTransactionTimeout + 2)

        while framesSinceRelease < FocusResetSettlePolicy.maximumWaitFrames {
            focusFrameCondition.lock()
            while focusFrameGeneration <= generation && liveViewIsActive() {
                guard focusFrameCondition.wait(until: deadline) else {
                    focusFrameCondition.unlock()
                    throw PTPIPClientSessionError.focusStateUnavailable
                }
            }
            let next = AuthoritativeFocusFrame(
                focus: latestLiveViewFocus, generation: focusFrameGeneration)
            focusFrameCondition.unlock()

            guard liveViewIsActive(), next.generation > generation else {
                throw PTPIPClientSessionError.focusStateUnavailable
            }
            framesSinceRelease += Int(next.generation - generation)
            generation = next.generation
            if let focus = next.focus {
                guard focus.coordinateWidth == coordinateWidth,
                    focus.coordinateHeight == coordinateHeight
                else {
                    throw PTPIPClientSessionError.focusStateUnavailable
                }
            }
            // The iOS shell counts every new header after release. A missing focus object or an
            // empty box list is authoritative evidence that the prior tracked target is gone, not
            // a reason to resurrect the pre-release box requirement.
            let focusBoxStillPresent = next.focus?.boxes.isEmpty == false
            if FocusResetSettlePolicy.shouldRecenter(
                framesSinceRelease: framesSinceRelease,
                isTrackingLatched:
                    focusBoxStillPresent && (next.focus?.isSubjectTrackingLatched ?? false),
                trackingAFActive:
                    focusBoxStillPresent && (next.focus?.trackingAFActive ?? false))
            {
                return next
            }
        }
        throw PTPIPClientSessionError.focusStateUnavailable
    }

    // MARK: - Event channel

    /// Starts one bounded background reader for the PTP-IP event socket.
    ///
    /// The Nikon body pushes asynchronous notifications on this socket. If no
    /// reader drains it, the camera's send buffer can eventually stall an
    /// otherwise healthy session. Parsed events retain their raw code and
    /// parameters, so callers never have to guess the meaning of a vendor
    /// event that the shared core has not classified yet.
    ///
    /// Idle reads time out normally and keep draining. Any other transport
    /// failure ends only this event stream and is passed to [onEnded] as an
    /// operator-facing message. PTP-IP owns independent command and event
    /// sockets: a closed event socket does not by itself prove that the
    /// command or live-view channel has failed. Those paths retain their own
    /// health checks and stay available until they fail or the owner tears the
    /// session down. The callback is delivered at most once. A session owns
    /// one drain for its lifetime; disconnect closes the event socket and
    /// joins its reader before tearing down the command socket.
    public func startEventDrain(
        onEvent: @escaping @Sendable (PTPEvent) -> Void,
        onEnded: @escaping @Sendable (String?) -> Void
    ) throws {
        transactionLock.lock()
        let closed = isClosed
        transactionLock.unlock()
        guard !closed else { throw PTPIPClientSessionError.connectionClosed }

        eventDrainCondition.lock()
        guard !eventDrainActive else {
            eventDrainCondition.unlock()
            throw PTPIPClientSessionError.eventDrainAlreadyActive
        }
        eventDrainActive = true
        eventDrainStopRequested = false
        eventDrainCondition.unlock()

        // Share the sink with the GetEventEx capture poll (see `pollDeviceEvents`) so both
        // channels route through one path; cleared in `finishEventDrain` before the listener
        // is released.
        // A renamed, registered or deleted custom Picture Control (`0xC10B`) makes the stored
        // names stale; the next Picture Control read fetches them again.
        let namesState = androidPictureControlNamesState
        let deliver: @Sendable (PTPEvent) -> Void = { event in
            if event.eventCode == .pictureControlAdjustChanged { namesState.markStale() }
            onEvent(event)
        }
        deviceEventSinkLock.lock()
        deviceEventSink = deliver
        deviceEventSinkLock.unlock()

        // The instant review reads the new object's handle from `ObjectAdded` on either
        // channel; the poll notes its events in `pollDeviceEvents`.
        let reviewTracker = stillReviewTracker
        Thread.detachNewThread { [self] in
            runEventDrain(
                onEvent: { event in
                    reviewTracker.note(event)
                    deliver(event)
                },
                onEnded: onEnded)
        }
    }

    /// Polls the camera's Nikon event queue (`GetEventEx` 0x941C) and returns the events it
    /// held. Nikon bodies deliver capture events (`ObjectAdded` 0x4002, `CaptureComplete`
    /// 0x400D) AND `DevicePropChanged` (0x4006) through THIS poll, not the PTP-IP event socket
    /// the drain reads; so a shutter fired ON THE CAMERA BODY, and a setting changed on the
    /// body, surface here. Parameter1 = 0 clears the queue after the read so the same events are
    /// not seen twice.
    ///
    /// Polled in EVERY chrome. It used to be gated to photography, where it was introduced for
    /// body-fired stills; that left cinema mode with no fast path for a body-side setting change
    /// and readouts trailing the ~20 s round-robin (#268). Chrome remains each consumer's test;
    /// `MonitorScreen`'s body-capture sync already applies it. Skipped while media mode owns the
    /// wire. Acquires the command-lifecycle lock non-blockingly so a poll driven off the live-view
    /// pump never stacks behind an in-flight control write and stalls the feed; the body's queue
    /// persists, so the next frame's poll picks up whatever a skipped one missed. Empty on a
    /// busy/non-OK answer.
    /// [verify-on-HW: the ZR's real GetEventEx cadence and which capture code(s) it emits]
    public func pollDeviceEvents() -> [PTPEvent] {
        timedDeviceEventPoll().events
    }

    /// One `GetEventEx` poll and what it cost, from request to answer. The cost is `nil` when
    /// no poll went out (the command channel was busy, media owns it) or the link failed; a
    /// refusal is still a round trip and still counts.
    private func timedDeviceEventPoll() -> (events: [PTPEvent], roundTripMilliseconds: Double?) {
        guard commandLifecycleLock.`try`() else { return ([], nil) }
        defer { commandLifecycleLock.unlock() }
        guard !isMediaModeActive else { return ([], nil) }
        let start = Self.monotonicNanoseconds()
        guard
            let result = try? executeTransaction(
                .getEventEx, parameters: [0], dataPhase: .dataIn)
        else { return ([], nil) }
        let roundTrip = Double(Self.monotonicNanoseconds() &- start) / 1_000_000
        guard result.operationResponse.responseCode == .ok else { return ([], roundTrip) }
        let events = PTPNikonEventList.parse(Array(result.data))
        stillReviewTracker.note(events)
        return (events, roundTrip)
    }

    /// Runs the read-only capability scan (``NikonCapabilityScanner``), taking the command lock
    /// per transaction so live view and controls interleave. Reads nothing while `isRecording`;
    /// a media session holding the command channel ends the scan as a lost link.
    public func capabilityScan(isRecording: Bool) -> NikonCapabilityScanReport {
        var scanner = NikonCapabilityScanner(isRecording: isRecording)
        let started = Self.monotonicNanoseconds()
        while let request = scanner.nextRequest(
            now: Double(Self.monotonicNanoseconds() &- started) / 1_000_000_000)
        {
            commandLifecycleLock.lock()
            let result =
                isMediaModeActive
                ? nil
                : try? executeTransaction(
                    request.operation, parameters: request.parameters, dataPhase: .dataIn)
            commandLifecycleLock.unlock()
            scanner.record(
                result.map { .answered($0.operationResponse.responseCode, $0.data) }
                    ?? .linkFailed)
        }
        return scanner.report
    }

    /// Stops the event reader by closing its dedicated socket, then waits only
    /// until the reader observes that closure. This is intentionally private:
    /// an active PTP-IP session needs its event socket drained continuously.
    private func stopEventDrain() {
        eventDrainCondition.lock()
        guard eventDrainActive else {
            eventDrainCondition.unlock()
            return
        }
        eventDrainStopRequested = true
        eventDrainCondition.unlock()

        #if os(Android)
            if usbTransport == nil {
                // Closing the PTP-IP event descriptor interrupts a blocked
                // poll immediately. USB interrupt reads are independently
                // bounded to one second, so closing the whole claimed device
                // here would incorrectly tear down command traffic.
                event?.close()
            }
        #else
            // Closing the event descriptor interrupts a blocked poll
            // immediately; the bounded wait below is only a guard against a
            // platform-level wake race, not a normal ten-second socket timeout.
            event?.close()
        #endif

        eventDrainCondition.lock()
        let deadline = Date().addingTimeInterval(eventDrainStopTimeout + 2)
        while eventDrainActive {
            guard eventDrainCondition.wait(until: deadline) else { break }
        }
        eventDrainCondition.unlock()
    }

    private func runEventDrain(
        onEvent: @escaping @Sendable (PTPEvent) -> Void,
        onEnded: @escaping @Sendable (String?) -> Void
    ) {
        #if os(Android)
            if let usbTransport {
                runUSBEventDrain(
                    transport: usbTransport,
                    onEvent: onEvent,
                    onEnded: onEnded
                )
                return
            }
        #endif
        guard let event, command != nil else {
            finishEventDrain(
                onEnded: onEnded,
                failure: PTPIPClientSessionError.connectionClosed.localizedDescription
            )
            return
        }
        var failure: String?
        while !eventDrainStopIsRequested() {
            do {
                // Mirror the iOS transport: unexpected packets and malformed
                // event payloads are skipped, while valid-but-unknown event
                // codes still surface through PTPEvent.rawEventCode.
                let packet = try event.readPacket()
                if packet.type == .probeRequest {
                    // Liveness ping (CIPA DC-005): the body treats a missing ProbeResponse
                    // as a dead initiator and closes the whole session. Answer immediately;
                    // a failed send means the link is genuinely gone and ends the drain.
                    try event.send(PTPIPPacket(type: .probeResponse, payload: packet.payload))
                    continue
                }
                guard let parsed = try? PTPEvent(from: packet) else { continue }
                onEvent(parsed)
            } catch let error as PTPIPClientSessionError {
                if case .timeout = error { continue }
                if !eventDrainStopIsRequested() {
                    failure = error.localizedDescription
                }
                break
            } catch {
                if !eventDrainStopIsRequested() {
                    failure = error.localizedDescription
                }
                break
            }
        }

        // The event reader is permanently finished for this socket. Release
        // its descriptor now while preserving the independent command link.
        if failure != nil { event.close() }
        finishEventDrain(onEnded: onEnded, failure: failure)
    }

    #if os(Android)
        /// USB PTP events arrive through the claimed interrupt endpoint. A
        /// short idle timeout is normal; any other failure closes the shared
        /// transport so Kotlin cannot continue presenting stale camera state.
        private func runUSBEventDrain(
            transport: AndroidUSBPTPTransport,
            onEvent: @escaping @Sendable (PTPEvent) -> Void,
            onEnded: @escaping @Sendable (String?) -> Void
        ) {
            var failure: String?
            while !eventDrainStopIsRequested() {
                do {
                    onEvent(try transport.nextEventSynchronously())
                } catch let error as AndroidUSBPTPTransportError {
                    if case .timeout = error { continue }
                    if !eventDrainStopIsRequested() {
                        failure = error.localizedDescription
                    }
                    break
                } catch {
                    if !eventDrainStopIsRequested() {
                        failure = error.localizedDescription
                    }
                    break
                }
            }

            if failure != nil {
                transport.close()
                transactionLock.lock()
                isClosed = true
                transactionLock.unlock()
            }
            finishEventDrain(onEnded: onEnded, failure: failure)
        }
    #endif

    /// Marks the single event reader inactive before calling Kotlin back: a
    /// listener may disconnect immediately, and must never wait for its own
    /// Swift-owned reader thread.
    private func finishEventDrain(
        onEnded: @escaping @Sendable (String?) -> Void,
        failure: String?
    ) {
        eventDrainCondition.lock()
        eventDrainActive = false
        eventDrainStopRequested = false
        eventDrainCondition.broadcast()
        eventDrainCondition.unlock()
        // Drop the capture-poll sink before the listener is released so a live-view poll cannot
        // route an event into a freed Kotlin reference. The lock serializes with an in-flight
        // poll delivery, so this returns only once no delivery is mid-callback.
        deviceEventSinkLock.lock()
        deviceEventSink = nil
        deviceEventSinkLock.unlock()
        onEnded(failure)
    }

    private func eventDrainStopIsRequested() -> Bool {
        eventDrainCondition.lock()
        defer { eventDrainCondition.unlock() }
        return eventDrainStopRequested
    }

    /// The cable reads 4 MiB per request; PTP-IP keeps Wi-Fi reads small.
    private var mediaTransferIsOverUSB: Bool {
        #if os(Android)
            if usbTransport != nil { return true }
        #endif
        return false
    }

    private var eventDrainStopTimeout: TimeInterval {
        #if os(Android)
            if usbTransport != nil { return 1 }
        #endif
        return Double(event?.timeoutMilliseconds ?? 1_000) / 1_000
    }

    // MARK: - Media ownership and transfer

    /// Gives media playback or transfer exclusive ownership without performing
    /// browse-specific preparation.
    public func enterMediaMode() {
        _ = claimMediaMode(refreshStorage: false)
    }

    /// Refreshes card capacity and gives media browsing/playback exclusive
    /// ownership of the camera's serialized command channel.
    ///
    /// The storage refresh and ownership transition share
    /// `commandLifecycleLock`, so a property bootstrap cannot slip between
    /// them. This lets Android render authoritative cards even when Media is
    /// opened before the initial monitor bootstrap finishes. An already-active
    /// media visit keeps its captured storage snapshot while reserving a newer
    /// ownership generation, without issuing a redundant card refresh.
    func enterMediaModeForBrowse() -> AndroidMediaBrowsePreparation {
        claimMediaMode(refreshStorage: true)
    }

    private func claimMediaMode(refreshStorage: Bool) -> AndroidMediaBrowsePreparation {
        commandLifecycleLock.lock()
        liveViewCondition.lock()
        let wasAlreadyActive = mediaModeActive
        liveViewCondition.unlock()
        if refreshStorage, !wasAlreadyActive {
            _ = refreshAndroidStorage()
        }
        mediaModeOwnershipGeneration =
            mediaModeOwnershipGeneration == UInt64.max ? 1 : mediaModeOwnershipGeneration + 1
        liveViewCondition.lock()
        mediaModeActive = true
        liveViewCondition.unlock()
        let preparation = AndroidMediaBrowsePreparation(
            readback: androidPropertyReadback(result: .mediaBusy),
            ownershipGeneration: mediaModeOwnershipGeneration)
        commandLifecycleLock.unlock()
        stopLiveView()
        return preparation
    }

    /// Releases media ownership so monitor live view may start again.
    public func exitMediaMode() {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        stopMediaTransfer()
        releaseMediaMode()
    }

    /// Releases only the failed browse generation that made this claim. A
    /// newer concurrent begin keeps ownership and is never unlocked by stale
    /// failure cleanup.
    func exitMediaMode(ifOwnedBy ownershipGeneration: UInt64) {
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        guard mediaModeOwnershipGeneration == ownershipGeneration else { return }
        stopMediaTransfer()
        releaseMediaMode()
    }

    /// Clears the media-ownership flag while `commandLifecycleLock` is held.
    private func releaseMediaMode() {
        liveViewCondition.lock()
        mediaModeActive = false
        liveViewCondition.broadcast()
        liveViewCondition.unlock()

        // A reset waiter sleeps on the focus condition. Stopping live view changes its exit gate
        // after the final focus-frame broadcast above, so wake it again after publishing inactive
        // state instead of making it wait for the transaction deadline.
        focusFrameCondition.lock()
        focusFrameCondition.broadcast()
        focusFrameCondition.unlock()
    }

    /// Whether the media surface currently owns the shared command channel.
    var isMediaModeActive: Bool {
        liveViewCondition.lock()
        defer { liveViewCondition.unlock() }
        return mediaModeActive
    }

    /// Resolves the true object size. Normal PTP metadata is sufficient below
    /// 4 GiB; its UINT32 sentinel routes large objects through Nikon's 64-bit
    /// `GetObjectSize` operation.
    public func resolvedObjectSize(handle: UInt32, reportedSize: UInt64) throws -> UInt64 {
        guard reportedSize == UInt64(UInt32.max) else { return reportedSize }
        guard mediaTransferOperations.contains(PTPOperationCode.getObjectSize.rawValue) else {
            throw PTPObjectTransferError.objectSizeResolutionUnsupported
        }
        let result = try transactExpectingOK(
            .getObjectSize, parameters: [handle], dataPhase: .dataIn)
        let size = try PTPObjectSize(data: result.data).bytes
        guard size > 0, size != UInt64(UInt32.max) else {
            throw PTPObjectTransferError.unresolvedObjectSize(reportedBytes: size)
        }
        return size
    }

    /// The object star-rating property (UINT16). Values 0/1/25/50/75/100 == Off…★★★★★;
    /// anything else rounds down to the nearest step. RAW stills don't carry it; a pair's
    /// JPEG/HEIF side does. [verify-on-HW]
    private static let ratingObjectPropCode: UInt32 = 0xDC8A

    /// Deletes one object from the card. Protected objects are refused by the body, and the
    /// release stays locked until the deletion completes. [verify-on-HW]
    public func deleteObject(handle: UInt32) throws {
        try transactExpectingOK(.deleteObject, parameters: [handle])
    }

    /// Reads one object's star rating (raw property value, not stars).
    public func objectRating(handle: UInt32) throws -> UInt16 {
        let result = try transactExpectingOK(
            .getObjectPropValue,
            parameters: [handle, Self.ratingObjectPropCode],
            dataPhase: .dataIn)
        guard result.data.count >= 2 else {
            throw PTPIPClientSessionError.operationRejected(.getObjectPropValue, .unknown)
        }
        return UInt16(result.data[result.data.startIndex])
            | (UInt16(result.data[result.data.startIndex + 1]) << 8)
    }

    /// Writes one object's star rating (raw property value).
    public func setObjectRating(handle: UInt32, value: UInt16) throws {
        try transactExpectingOK(
            .setObjectPropValue,
            parameters: [handle, Self.ratingObjectPropCode],
            dataPhase: .dataOut,
            dataOut: Data([UInt8(value & 0xFF), UInt8(value >> 8)]))
    }

    /// Starts a progressive object transfer on one facade-owned thread.
    ///
    /// Protocol policy stays in the shared core: the cursor selects standard
    /// `GetPartialObject` or Nikon `GetPartialObjectEx`, owns the chunk size
    /// (4 MiB over USB, 1 MiB over Wi-Fi, as on iOS), validates every advance,
    /// and maintains the 64-bit offset. All callbacks are serialized on the pump
    /// thread, with exactly one terminal callback after the final chunk.
    public func startMediaTransfer(
        handle: UInt32,
        reportedSize: UInt64,
        resumeOffset: UInt64 = 0,
        onStarted: @escaping @Sendable (UInt64) -> Void,
        onChunk: @escaping @Sendable (UInt64, Data) -> Bool,
        onCompleted: @escaping @Sendable (UInt64) -> Void,
        onStopped: @escaping @Sendable (UInt64) -> Void,
        onFailed: @escaping @Sendable (String) -> Void
    ) throws {
        try startCheckedMediaTransfer(
            handle: handle, reportedSize: reportedSize, resumeOffset: resumeOffset,
            onStarted: { onStarted($0); return true }, onChunk: onChunk,
            onCompleted: onCompleted, onStopped: onStopped, onFailed: onFailed)
    }

    func startCheckedMediaTransfer(
        handle: UInt32,
        reportedSize: UInt64,
        resumeOffset: UInt64 = 0,
        onStarted: @escaping @Sendable (UInt64) -> Bool,
        onChunk: @escaping @Sendable (UInt64, Data) -> Bool,
        onCompleted: @escaping @Sendable (UInt64) -> Void,
        onStopped: @escaping @Sendable (UInt64) -> Void,
        onFailed: @escaping @Sendable (String) -> Void
    ) throws {
        guard isMediaModeActive else {
            throw PTPIPClientSessionError.mediaModeRequired
        }
        let totalBytes = try resolvedObjectSize(handle: handle, reportedSize: reportedSize)
        let cursor = try PTPObjectTransferCursor(
            objectHandle: handle,
            totalBytes: totalBytes,
            resumeOffset: resumeOffset,
            chunkSize: PTPObjectTransferCursor.chunkSize(overUSB: mediaTransferIsOverUSB),
            supportsExtendedReads: mediaTransferOperations.contains(
                PTPOperationCode.getPartialObjectEx.rawValue))

        mediaTransferCondition.lock()
        guard !mediaTransferActive else {
            mediaTransferCondition.unlock()
            throw PTPIPClientSessionError.connectionFailed(
                "A camera-media transfer is already active.")
        }
        mediaTransferActive = true
        mediaTransferStopRequested = false
        mediaTransferCondition.unlock()

        Thread.detachNewThread { [self] in
            runMediaTransfer(
                cursor: cursor,
                onStarted: onStarted,
                onChunk: onChunk,
                onCompleted: onCompleted,
                onStopped: onStopped,
                onFailed: onFailed)
        }
    }

    /// Stops and joins the active object transfer. The in-flight camera read
    /// remains bounded by the command socket timeout. Safe when idle.
    public func stopMediaTransfer() {
        mediaTransferCondition.lock()
        defer { mediaTransferCondition.unlock() }
        guard mediaTransferActive else { return }
        mediaTransferStopRequested = true
        let deadline = Date().addingTimeInterval(
            commandTransactionTimeout + 2)
        while mediaTransferActive {
            guard mediaTransferCondition.wait(until: deadline) else { return }
        }
    }

    /// Validate the read against a proposed cursor, then commit only a durable cache write.
    static func transferChunks(
        cursor: inout PTPObjectTransferCursor, stopped: () -> Bool,
        read: (PTPPartialObjectRequest) throws -> Data,
        onStarted: (UInt64) -> Bool, onChunk: (UInt64, Data) -> Bool
    ) throws {
        guard onStarted(cursor.totalBytes) else {
            throw PTPIPClientSessionError.connectionFailed("The progressive media cache could not start.")
        }
        while !stopped(), let request = try cursor.nextRequest() {
            let data = try read(request)
            var next = cursor
            try next.advance(by: UInt64(data.count))
            guard onChunk(cursor.offset, data) else {
                throw PTPIPClientSessionError.connectionFailed(
                    "The progressive media cache rejected a camera chunk.")
            }
            cursor = next
        }
    }

    private func runMediaTransfer(
        cursor initialCursor: PTPObjectTransferCursor,
        onStarted: (UInt64) -> Bool,
        onChunk: (UInt64, Data) -> Bool,
        onCompleted: (UInt64) -> Void,
        onStopped: (UInt64) -> Void,
        onFailed: (String) -> Void
    ) {
        var cursor = initialCursor
        do {
            try Self.transferChunks(
                cursor: &cursor, stopped: mediaTransferStopIsRequested,
                read: { request in
                    try transactExpectingOK(
                        request.operationCode, parameters: request.parameters, dataPhase: .dataIn
                    ).data
                },
                onStarted: onStarted, onChunk: onChunk)
            if mediaTransferStopIsRequested() {
                onStopped(cursor.offset)
            } else {
                onCompleted(cursor.totalBytes)
            }
        } catch {
            onFailed(error.localizedDescription)
        }

        mediaTransferCondition.lock()
        mediaTransferActive = false
        mediaTransferStopRequested = false
        mediaTransferCondition.broadcast()
        mediaTransferCondition.unlock()
    }

    private func mediaTransferStopIsRequested() -> Bool {
        mediaTransferCondition.lock()
        defer { mediaTransferCondition.unlock() }
        return mediaTransferStopRequested
    }

    // MARK: - Live view

    /// Default poll cadence: fixed 60 Hz target (same as
    /// ``AndroidLiveViewPolicyWire/targetFrameRate``).
    public static let liveViewFrameIntervalNanoseconds: UInt64 =
        AndroidLiveViewPolicyWire.standardFrameIntervalNanoseconds

    /// Fastest accepted preview pull (~60 fps).
    public static let minimumLiveViewFrameIntervalNanoseconds: UInt64 =
        AndroidLiveViewPolicyWire.minimumFrameIntervalNanoseconds

    /// Slowest accepted configure interval (validation only; policy always
    /// targets 60 Hz).
    public static let maximumLiveViewFrameIntervalNanoseconds: UInt64 =
        AndroidLiveViewPolicyWire.maximumFrameIntervalNanoseconds

    /// Starts live view and pumps frames from a dedicated background thread.
    ///
    /// Synchronous start, asynchronous stream: the prohibition read, `StartLiveView` and the
    /// `DeviceReady` readiness poll (``NikonLiveViewEntry``, the iOS session's order) run on
    /// the caller's thread and throw on failure; when this returns, the pump
    /// thread is running and neither callback has fired yet. `onFrame` and
    /// `onEnded` are then all delivered from that one pump thread; `onEnded`
    /// fires exactly once, after the final frame, whether the stream ends by
    /// `stopLiveView`, `disconnect`, a transport error, or a watchdog stall.
    ///
    /// Backpressure is latest-wins by construction: frames are *pulled* one at
    /// a time and delivered synchronously, so a slow consumer polls less often
    /// and each poll returns the camera's newest frame; nothing queues.
    /// Poll pacing uses an absolute schedule (`start + n × interval`), never an
    /// elapsed-time gate, per the wall-clock aliasing lesson.
    public func startLiveView(
        frameIntervalNanoseconds: UInt64? = nil,
        onFrame: @escaping @Sendable (PTPLiveViewFrame, Int64) -> Void,
        onEnded: @escaping @Sendable () -> Void
    ) throws {
        liveViewCondition.lock()
        guard !mediaModeActive else {
            liveViewCondition.unlock()
            throw PTPIPClientSessionError.mediaModeActive
        }
        guard !liveViewPumpActive else {
            liveViewCondition.unlock()
            throw PTPIPClientSessionError.liveViewAlreadyActive
        }
        liveViewPumpActive = true
        liveViewStopRequested = false
        let effectiveFrameIntervalNanoseconds =
            frameIntervalNanoseconds ?? configuredLiveViewFrameIntervalNanoseconds
        liveViewCondition.unlock()

        do {
            focusFrameCondition.lock()
            latestLiveViewFocus = nil
            latestZoomWindow = nil
            focusFrameGeneration = 0
            focusFrameCondition.unlock()
            try requireLiveViewAllowed()
            try transactExpectingOK(.startLiveView)
            try waitForDeviceReady()
            readMovieRecordProhibitionOnce()
        } catch {
            liveViewCondition.lock()
            liveViewPumpActive = false
            liveViewCondition.unlock()
            throw error
        }

        Thread.detachNewThread { [self] in
            // The pump feeds the picture, so tell the scheduler that.
            //
            // It was inheriting whatever nice value the caller's pool thread had, zero, while
            // the UI and render threads run at -10. A bursty copy-heavy thread at default
            // priority is exactly the workload a big.LITTLE governor parks on an efficiency core
            // and ramps slowly, which is a far better explanation for "noticeably late on one
            // vendor's silicon and not another's" than any per-byte cost, because the byte costs
            // are the same on both. `THREAD_PRIORITY_DISPLAY` is -4, the value the platform uses
            // for work that has to make a frame deadline.
            //
            // On Linux `setpriority(PRIO_PROCESS, 0, …)` applies to the CALLING THREAD, which is
            // what Android's own `Process.setThreadPriority` does underneath. Advisory: if the
            // process rlimit refuses it the call fails and the pump runs exactly as it did
            // before, so there is nothing to fall back to.
            setpriority(PRIO_PROCESS, 0, -4)
            runLiveViewPump(
                frameIntervalNanoseconds: effectiveFrameIntervalNanoseconds,
                onFrame: onFrame, onEnded: onEnded)
        }
    }

    /// Stops the live-view pump and blocks until it has exited; which
    /// includes the pump's best-effort `EndLiveView`, so the camera is never
    /// left streaming (the heat-audit rule). Bounded by the socket timeout
    /// plus margin; a no-op when no pump is running. Safe to call repeatedly.
    public func stopLiveView() {
        liveViewCondition.lock()
        defer { liveViewCondition.unlock() }
        guard liveViewPumpActive else { return }
        liveViewStopRequested = true
        let deadline = Date().addingTimeInterval(
            commandTransactionTimeout + 2)
        while liveViewPumpActive {
            guard liveViewCondition.wait(until: deadline) else {
                // The pump overran the bound (a trickling read can hold one transaction alive
                // past any per-poll timeout). Un-latch the flag so the NEXT start can proceed;
                // a permanently stuck `liveViewPumpActive` turned every later start into
                // `liveViewAlreadyActive` and a full reconnect loop. The zombie pump still sees
                // stopRequested and exits when its read finally returns; its transactions
                // serialize behind the transaction lock, so the worst case is delay, not
                // corruption.
                liveViewPumpActive = false
                return
            }
        }
    }

    /// The post-`StartLiveView` readiness poll, the iOS session's rule (``NikonLiveViewEntry``):
    /// `DeviceReady` until OK while it answers Device_Busy, 40 attempts 50 ms apart; any other
    /// answer means the body ended live view, so the attempt fails at once.
    private func waitForDeviceReady() throws {
        for _ in 0..<NikonLiveViewEntry.readinessPollLimit {
            let ready = try executeTransaction(.deviceReady)
            switch NikonLiveViewReadiness(response: ready.operationResponse.responseCode) {
            case .ready:
                return
            case .keepPolling:
                Thread.sleep(
                    forTimeInterval: Double(NikonLiveViewEntry.readinessPollIntervalMilliseconds)
                        / 1_000)
            case .refused(let response):
                throw PTPIPClientSessionError.operationRejected(.deviceReady, response)
            }
        }
        throw PTPIPClientSessionError.timeout("Device readiness polling")
    }

    /// Reads `LiveViewProhibitionCondition` until ``NikonLiveViewEntry/gate(_:read:)`` says start
    /// or refuse; never sends `StartLiveView` while the body names a factor. A failed read is
    /// unknown and never blocks live view.
    private func requireLiveViewAllowed() throws {
        var read = 1
        while true {
            let data = try? readProperty(.liveViewProhibitionCondition)
            let prohibition = data.flatMap(NikonLiveViewProhibition.init(propertyData:))
            switch NikonLiveViewEntry.gate(prohibition, read: read) {
            case .start:
                return
            case .wait:
                read += 1
                Thread.sleep(
                    forTimeInterval: Double(NikonLiveViewEntry.prohibitionReadIntervalMilliseconds)
                        / 1_000)
            case .refuse(let prohibition):
                throw NikonLiveViewProhibitedError(prohibition: prohibition)
            }
        }
    }

    /// `MovieRecProhibitionCondition` (`0xD0A4`) as read when live view first ran this session,
    /// or `nil` before then or when the body did not answer. Diagnostics only: the spec leaves
    /// the value unfixed until live view runs, which is why it is read here and not at connect.
    public var movieRecordProhibitionWhenLiveViewStarted: UInt32? {
        roundTripLock.lock()
        defer { roundTripLock.unlock() }
        return movieRecordProhibitionAtLiveView
    }

    private func readMovieRecordProhibitionOnce() {
        roundTripLock.lock()
        let alreadyRead = movieRecordProhibitionRead
        movieRecordProhibitionRead = true
        roundTripLock.unlock()
        guard !alreadyRead else { return }
        let value = (try? readProperty(.movieRecProhibitionCondition))
            .flatMap { $0.count >= 4 ? ByteCoding.readUInt32LE(Array($0), at: 0) : nil }
        roundTripLock.lock()
        movieRecordProhibitionAtLiveView = value
        roundTripLock.unlock()
    }

    /// Polls the Nikon event queue once and routes any events into the socket drain's sink, so
    /// a shutter fired ON THE BODY reaches Kotlin exactly as a socket event would. Called from
    /// the live-view pump thread, which is already JVM-attached for frame delivery, so the sink
    /// (a JNI callback) runs on a valid thread. The sink lock is held across delivery so a
    /// concurrent drain teardown cannot release the Kotlin listener mid-callback.
    /// Polls the body's event queue, hands what it held to the sink, and returns what the poll
    /// itself cost (sink delivery excluded).
    private func deliverPolledDeviceEvents() -> Double? {
        let (events, roundTrip) = timedDeviceEventPoll()
        guard !events.isEmpty else { return roundTrip }
        deviceEventSinkLock.lock()
        defer { deviceEventSinkLock.unlock() }
        guard let sink = deviceEventSink else { return roundTrip }
        for event in events { sink(event) }
        return roundTrip
    }

    /// Pump body: fetch → deliver → sleep-to-schedule, until stop, a stall, or
    /// a transport error, then best-effort `EndLiveView` and exactly one
    /// `onEnded`.
    private func runLiveViewPump(
        frameIntervalNanoseconds: UInt64,
        onFrame: (PTPLiveViewFrame, Int64) -> Void,
        onEnded: () -> Void
    ) {
        let startNanos = Self.monotonicNanoseconds()
        var pollIndex: UInt64 = 0
        // Body-event polls are paced by what one costs on THIS link against the frames actually
        // arriving (the shared rule iOS runs). A fixed stride of 8 turned into a visible periodic
        // hitch on router Wi-Fi, and polled no faster on a cable that could afford it.
        var eventPollCadence = LiveViewEventPollCadence(
            configuredFramePeriodMilliseconds: Double(frameIntervalNanoseconds) / 1_000_000)
        // Arrival is not liveness. A wedged body keeps answering `GetLiveViewImageEx` with the
        // same cached JPEG, so every frame parses, every readout claims health, and a dead stream
        // sits there indefinitely (#283). The shared ``LiveViewWatchdog`` is the ONE definition of
        // that rule; same thresholds the iOS shell runs, so a stall is a stall on both platforms.
        var watchdog = LiveViewWatchdog()
        var bodyBusyHoldStart: Date?
        while !liveViewStopIsRequested() {
            do {
                // The frame fetch is the only transfer big enough to measure the LINK by: a
                // keep-alive answers in milliseconds on a link too narrow to carry the operator's
                // preset. Deliberately not an RTT sample; see `recordRoundTrip`.
                let transferStartNanos = Self.monotonicNanoseconds()
                let result = try transactExpectingOK(.getLiveViewImageEx, dataPhase: .dataIn)
                recordFrameTransfer(
                    bytes: result.data.count,
                    seconds: Double(Self.monotonicNanoseconds() &- transferStartNanos) / 1e9)
                let frame = try PTPLiveViewObject.frame(from: result.data)
                // Signed with the payload, and BEFORE delivery, so the clock measures the camera's
                // stream rather than the Kotlin consumer's; a replayed cached JPEG is then read
                // as the stall it is instead of a healthy stream.
                watchdog.recordGoodFrame(at: Date(), signature: LiveFrameSignature.of(frame.jpeg))
                focusFrameCondition.lock()
                latestLiveViewFocus = frame.focus
                latestZoomWindow = frame.zoomWindow
                focusFrameGeneration &+= 1
                focusFrameCondition.broadcast()
                focusFrameCondition.unlock()
                onFrame(frame, Int64(Self.monotonicNanoseconds()))
                // Nikon delivers a body-fired capture (ObjectAdded / CaptureComplete) and a
                // body-side setting change (DevicePropChanged) through the GetEventEx poll, NOT
                // the PTP-IP event socket the drain reads; so poll the queue every Nth frame, in
                // every chrome, and route both into the SAME sink the socket drain feeds. Inline
                // in this serial pump = inherently single-flight, one poll at most.
                let deliveredAt = Double(Self.monotonicNanoseconds()) / 1_000_000
                if eventPollCadence.frameDelivered(atMilliseconds: deliveredAt),
                    let roundTrip = deliverPolledDeviceEvents()
                {
                    eventPollCadence.pollCompleted(roundTripMilliseconds: roundTrip)
                }
            } catch is PTPLiveViewObjectError {
                // A single unparsable frame is stream jitter, not a stream death; skip it. The
                // watchdog's consecutive-bad budget is what separates jitter from a body emitting
                // garbage, and a good frame clears the streak.
                watchdog.recordBadFrame()
            } catch let error as PTPIPClientSessionError {
                // Nikon returns DeviceBusy around movie-rec start/stop and during
                // body-side encoder handoff. Treating that as stream death called
                // EndLiveView, and StartLiveView often fails for the rest of the
                // take; operator-visible as a frozen feed until recording stops.
                if case .operationRejected(_, .deviceBusy) = error {
                    // Fall through to schedule sleep and retry the next poll; but only until the
                    // watchdog's no-frame window, instead of forever. iOS restarts on the FIRST
                    // busy answer; keeping the retry and bounding it leaves Android strictly more
                    // patient than the baseline, while a busy spell that outlasts the whole stall
                    // window still ends the stream; it is a frozen feed by any definition.
                } else {
                    break  // Hard rejection / closed session: the stream is over.
                }
            } catch {
                break  // Transport error: the stream is over.
            }
            watchdog.check(at: Date())
            // The signal bars' ONLY honest view of this loop. Neither value can be observed from
            // Kotlin; the bad frame was swallowed by the catch above and never crossed JNI, and
            // the shell can only time arrivals; so the score read a degrading body as healthy
            // right up to the restart. Published per poll, and as a timestamp, so freshness keeps
            // ageing while a dying fetch sits blocked in the socket read above.
            publishLiveViewStreamHealth(
                AndroidLiveViewStreamHealth(
                    lastGoodFrameAt: watchdog.lastGoodFrameAt,
                    consecutiveBadFrames: watchdog.consecutiveBadFrames))
            if watchdog.status == .stalled {
                // A replaying body whose COMMAND channel still answers is busy on its own screen;
                // a menu, playback, image review; not dead. Ending the stream restarts it, and
                // `StartLiveView` forces the body back to its shooting screen: that is what kept
                // slamming the operator's menu shut every few seconds (#297). Hold with slow pulls
                // instead; a changed payload ends the hold by itself, and the bounded window keeps
                // a genuinely wedged body (#283) self-healing, just on a patient clock.
                //
                // The probe costs a transaction, so it is only asked on the replay stall it can
                // explain; a silent link would pay the whole socket timeout to learn nothing.
                let commandChannelAnswers =
                    watchdog.isRepeatingLastFrame && (try? pollStillReleaseReadiness()) != nil
                if BodyBusyHoldPolicy.shouldHold(
                    isRepeatingLastFrame: watchdog.isRepeatingLastFrame,
                    commandChannelAnswers: commandChannelAnswers)
                {
                    let holdStart = bodyBusyHoldStart ?? Date()
                    bodyBusyHoldStart = holdStart
                    if Date().timeIntervalSince(holdStart) < BodyBusyHoldPolicy.maxHoldSeconds {
                        Thread.sleep(forTimeInterval: BodyBusyHoldPolicy.holdPullIntervalSeconds)
                        continue
                    }
                }
                // Ending the pump IS the recovery signal: `onEnded` is what the Kotlin frame
                // source restarts on, and it escalates to a session reconnect after a few rapid
                // ends; the same restart-then-reconnect two-step the iOS loop runs.
                break
            }
            bodyBusyHoldStart = nil
            // Absolute schedule: poll k is due at start + k × interval. When a
            // fetch overruns, re-anchor to now instead of accumulating debt;
            // an elapsed>=interval gate against a paced source only ever locks
            // onto source/N (the wall-clock aliasing lesson, 4ae1544).
            pollIndex += 1
            let elapsed = Self.monotonicNanoseconds() - startNanos
            let due = pollIndex * frameIntervalNanoseconds
            if due > elapsed {
                Thread.sleep(forTimeInterval: Double(due - elapsed) / 1_000_000_000)
            } else {
                pollIndex = elapsed / frameIntervalNanoseconds
            }
        }

        // No pump, no pump-authored health: the shell's own observations take back over rather than
        // a frozen streak outliving the stream that produced it (and a restarted pump publishing
        // its predecessor's verdict on the first poll).
        publishLiveViewStreamHealth(nil)

        // Release the camera's encoder before signalling the stream end;
        // never leave the body streaming to nobody (the heat-audit EndLiveView
        // rule). Best-effort: on a dead link this fails fast and teardown
        // proceeds.
        _ = try? transactExpectingOK(.endLiveView)

        // `onEnded` before the join broadcast, so a returned `stopLiveView`
        // (and therefore `disconnect`) guarantees the terminal callback has
        // already been delivered.
        onEnded()
        liveViewCondition.lock()
        liveViewPumpActive = false
        liveViewStopRequested = false
        liveViewCondition.unlock()

        // A reset waiter sleeps on the focus condition and checks live-view state while holding
        // it. Publish inactive state first, then clear/broadcast focus, so the waiter cannot wake,
        // still see an active pump, and sleep forever after the final frame.
        focusFrameCondition.lock()
        latestLiveViewFocus = nil
        focusFrameCondition.broadcast()
        focusFrameCondition.unlock()

        // Wake stopLiveView only after the focus waiter has observed the terminal state. This also
        // preserves the contract that onEnded ran before stopLiveView returns.
        liveViewCondition.lock()
        liveViewCondition.broadcast()
        liveViewCondition.unlock()
    }

    private func liveViewStopIsRequested() -> Bool {
        liveViewCondition.lock()
        defer { liveViewCondition.unlock() }
        return liveViewStopRequested
    }

    /// `CLOCK_MONOTONIC` in nanoseconds; frame timestamps that match the
    /// semantics of Kotlin's `System.nanoTime()`.
    static func monotonicNanoseconds() -> UInt64 {
        var time = timespec()
        clock_gettime(CLOCK_MONOTONIC, &time)
        return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }

    /// Latest successful serialized PTP request/response duration, or nil
    /// before any transaction and after disconnect.
    public func latestCommandRoundTripMilliseconds() -> Double? {
        roundTripLock.lock()
        defer { roundTripLock.unlock() }
        return latestRoundTripMillisecondsStorage
    }

    /// Measured link throughput, or `nil` before the first frame of this session.
    public func latestLinkThroughputMegabitsPerSecond() -> Double? {
        roundTripLock.lock()
        defer { roundTripLock.unlock() }
        return throughputStorage.megabitsPerSecond
    }

    /// Live-view stream health as the PUMP sees it, or `nil` when no pump is running; the
    /// shell's own frame observations then stand. See ``AndroidLiveViewStreamHealth`` for why
    /// Kotlin cannot produce either value itself.
    public func latestLiveViewStreamHealth() -> AndroidLiveViewStreamHealth? {
        roundTripLock.lock()
        defer { roundTripLock.unlock() }
        return liveViewStreamHealthStorage
    }

    private func publishLiveViewStreamHealth(_ health: AndroidLiveViewStreamHealth?) {
        roundTripLock.lock()
        liveViewStreamHealthStorage = health
        roundTripLock.unlock()
    }

    private func recordFrameTransfer(bytes: Int, seconds: Double) {
        roundTripLock.lock()
        throughputStorage.record(bytes: bytes, seconds: seconds)
        roundTripLock.unlock()
    }

    private func recordRoundTrip(startNanoseconds: UInt64, endNanoseconds: UInt64) {
        guard endNanoseconds > startNanoseconds else { return }
        let milliseconds = Double(endNanoseconds - startNanoseconds) / 1_000_000
        guard milliseconds.isFinite, milliseconds > 0 else { return }
        roundTripLock.lock()
        latestRoundTripMillisecondsStorage = milliseconds
        roundTripLock.unlock()
    }

    private func clearRoundTrip() {
        roundTripLock.lock()
        latestRoundTripMillisecondsStorage = nil
        roundTripLock.unlock()
    }

    // MARK: - Teardown

    /// Graceful teardown: best-effort `CloseSession` so the camera releases its
    /// session slot immediately, THEN drop both sockets; the same semantics as
    /// the iOS reconnect-wedge fix (`NativeCameraSession.shutdown`). Bounded:
    /// the read timeout is dropped to 2 s **before** joining live view / media
    /// / CloseSession, so a dead link cannot stall teardown for the full
    /// 10 s command poll. Safe to call more than once.
    ///
    /// A running live-view pump is stopped (and joined) first, so the wire
    /// order on teardown is always `EndLiveView` → `CloseSession`.
    public func disconnect() {
        focusRackRuns.requestStopCurrent()
        commandLifecycleLock.lock()
        defer { commandLifecycleLock.unlock() }
        // Bound every remaining join before waiting: EndLiveView, media stop,
        // and CloseSession all inherit the shortened command timeout.
        command?.timeoutMilliseconds = 2_000
        // The event socket gets the same shortened bound: the drain can be blocked in the
        // liveness-probe answer's send against a stalled link, and teardown holds the
        // command-lifecycle lock while it waits for the drain to exit.
        event?.timeoutMilliseconds = 2_000
        #if os(Android)
            // USB shares the same 2 s teardown budget as Wi‑Fi CloseSession.
            // (executeTransactionSynchronously still takes an explicit deadline.)
        #endif
        stopEventDrain()
        stopMediaTransfer()
        releaseMediaMode()
        stopLiveView()
        transactionLock.lock()
        let alreadyClosed = isClosed
        isClosed = true
        transactionLock.unlock()
        guard !alreadyClosed else { return }

        #if os(Android)
            if let usbTransport {
                _ = try? usbTransport.executeTransactionSynchronously(
                    operationCode: .closeSession,
                    deadline: .seconds(2)
                )
                usbTransport.close()
                clearRoundTrip()
                return
            }
        #endif
        _ = try? executeTransaction(.closeSession)
        command?.close()
        event?.close()
        clearRoundTrip()
    }

    // MARK: - Transaction executor

    // Internal (not private): the media-browse slice (MediaBrowse.swift)
    // extends the session with object/storage transactions.
    @discardableResult
    func transactExpectingOK(
        _ operationCode: PTPOperationCode,
        parameters: [UInt32] = [],
        dataPhase: PTPDataPhase = .noDataOrDataIn,
        dataOut: Data? = nil
    ) throws -> PTPIPTransactionResult {
        let result = try executeTransaction(
            operationCode,
            parameters: parameters,
            dataPhase: dataPhase,
            dataOut: dataOut)
        guard result.operationResponse.responseCode == .ok else {
            throw PTPIPClientSessionError.operationRejected(
                operationCode, result.operationResponse.responseCode)
        }
        return result
    }

    /// Executes one full PTP transaction on the command channel: operation
    /// request, optional host-to-camera data phase, then packets in until
    /// `Operation_Response`, collected by the core.
    func executeTransaction(
        _ operationCode: PTPOperationCode,
        transactionID explicitTransactionID: UInt32? = nil,
        parameters: [UInt32] = [],
        dataPhase: PTPDataPhase = .noDataOrDataIn,
        dataOut: Data? = nil,
        focusRackCancellation: NikonFocusRackCancellation? = nil,
        focusRackAuthority: (@Sendable () -> Bool)? = nil
    ) throws -> PTPIPTransactionResult {
        #if os(Android)
            if let usbTransport {
                let result = try usbTransport.executeTransactionSynchronously(
                    operationCode: operationCode,
                    transactionID: explicitTransactionID,
                    parameters: parameters,
                    dataPhase: dataPhase,
                    dataOut: dataOut,
                    focusRackCancellation: focusRackCancellation,
                    focusRackAuthority: focusRackAuthority
                )
                if let milliseconds = usbTransport.latestCommandRoundTripMilliseconds() {
                    roundTripLock.lock()
                    latestRoundTripMillisecondsStorage = milliseconds
                    roundTripLock.unlock()
                }
                return result
            }
        #endif
        transactionLock.lock()
        defer { transactionLock.unlock() }

        if focusRackCancellation?.isStopRequested == true || focusRackAuthority?() == false {
            throw NativeCameraSessionError.commandAuthorityExpired
        }

        guard let command else {
            throw PTPIPClientSessionError.connectionClosed
        }
        // Whole-transaction backstop, the iOS transport's fifteen seconds ported: a healthy
        // command completes in well under a second, a focus-motor handoff in single-digit
        // seconds, and a 1 MB media chunk in a few; so anything that outlives this is a wedged
        // or byte-dribbling camera holding the gate, and with it record-stop, AF, and every
        // queued write.
        command.beginTransactionDeadline(nanoseconds: commandTransactionDeadlineNanoseconds)
        defer { command.clearTransactionDeadline() }
        let roundTripStart = Self.monotonicNanoseconds()

        let transactionID = explicitTransactionID ?? nextTransactionID
        if explicitTransactionID == nil {
            nextTransactionID += 1
        }
        let request = PTPOperationRequest(
            dataPhase: dataPhase,
            operationCode: operationCode,
            transactionID: transactionID,
            parameters: parameters)
        // A partial send, read timeout or malformed response poisons this channel. Close
        // before releasing transactionLock so a queued command cannot inherit a late reply.
        var collected = false
        defer { if !collected { command.close() } }
        try command.send(
            PTPIPPacket(type: .operationRequest, payload: Data(request.payloadBytes)))
        if let dataOut {
            try command.send(
                PTPIPPacket(
                    type: .startData,
                    payload: Data(
                        PTPDataPayloads.startData(
                            transactionID: transactionID,
                            totalLength: UInt64(dataOut.count)))))
            try command.send(
                PTPIPPacket(
                    type: .endData,
                    payload: Data(
                        PTPDataPayloads.endData(transactionID: transactionID, data: dataOut))))
        }

        var collector = PTPIPTransactionCollector(request: request)
        while true {
            if let result = try collector.consume(command.readPacket()) {
                collected = true
                recordRoundTrip(
                    startNanoseconds: roundTripStart,
                    endNanoseconds: Self.monotonicNanoseconds())
                return result
            }
        }
    }

    /// Uppercase hex without `String(format:)` (which drags umbrella Foundation
    /// on Android; see the feasibility doc's ICU finding).
    static func hexString<Value: BinaryInteger>(_ value: Value) -> String {
        String(value, radix: 16, uppercase: true)
    }

    private var commandTransactionTimeout: TimeInterval {
        #if os(Android)
            if usbTransport != nil { return 10 }
        #endif
        return Double(command?.timeoutMilliseconds ?? 10_000) / 1_000
    }
}

/// A blocking POSIX TCP socket with poll-bounded I/O; the facade twin of the
/// iOS shell's `PTPIPSocket`, minus the Dispatch queue (callers here are plain
/// JVM/test threads). Compiles against Darwin, Glibc, and bionic libc.
// SAFETY: `@unchecked Sendable`; the descriptor is guarded by `descriptorLock`;
// I/O is serialized by the owning session's transaction lock.
final class PosixTCPSocket: @unchecked Sendable {
    init(host: String, port: UInt16, label: String, timeoutMilliseconds: Int32) {
        self.host = host
        self.port = port
        self.label = label
        self.pollTimeout = timeoutMilliseconds
    }

    private let host: String
    private let port: UInt16
    private let label: String
    /// Whole-transaction deadline, set by the session for the duration of one command
    /// transaction and cleared after. Only the transaction thread touches it (command I/O is
    /// serialized by the session's transaction lock), so it needs no lock of its own. The event
    /// socket never carries one; its waits are legitimately idle for minutes.
    private var transactionDeadlineNanos: UInt64?

    /// Arms the deadline for the transaction that is about to run.
    func beginTransactionDeadline(nanoseconds: UInt64) {
        transactionDeadlineNanos = PTPIPClientSession.monotonicNanoseconds() &+ nanoseconds
    }

    func clearTransactionDeadline() {
        transactionDeadlineNanos = nil
    }
    /// Per-poll timeout; mutable so teardown can shorten it (see `disconnect`).
    var timeoutMilliseconds: Int32 {
        get { descriptorLock.withLock { pollTimeout } }
        set { descriptorLock.withLock { pollTimeout = newValue } }
    }
    private var pollTimeout: Int32
    private let descriptorLock = NSLock()
    // The event drain can still be in poll when teardown interrupts it. Keep the
    // descriptor allocated through the last send or receive, as on the iOS queue.
    private let ioLock = NSLock()
    private var descriptor: Int32 = -1
    private var readBuffer = PTPIPReadBuffer()
    /// The errno behind the last `socketError` this socket raised, or 0. The connect wake reads it
    /// to tell a silent host from one that refused service; the wrapped message stays the copy a
    /// person reads.
    private(set) var lastErrno: Int32 = 0

    func open(using openStream: (@Sendable () throws -> Int32)? = nil) throws {
        close()
        if let openStream {
            storeDescriptor(try openStream())
            return
        }

        var address = sockaddr_in()
        #if canImport(Darwin)
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            throw PTPIPClientSessionError.nonNumericHost
        }

        let newDescriptor = socket(AF_INET, SOCK_STREAM, Int32(IPPROTO_TCP))
        guard newDescriptor >= 0 else {
            throw socketError(errno, context: "\(label) socket")
        }
        storeDescriptor(newDescriptor)

        var noDelay: Int32 = 1
        setsockopt(
            newDescriptor, Int32(IPPROTO_TCP), TCP_NODELAY, &noDelay,
            socklen_t(MemoryLayout<Int32>.size))
        #if canImport(Darwin)
            var noSigPipe: Int32 = 1
            setsockopt(
                newDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe,
                socklen_t(MemoryLayout<Int32>.size))
        #endif
        // Match the iOS twin's socket tuning: keepalive detects a half-open link (an AP that
        // dropped the association without a FIN) within ~30 s instead of never, and the
        // enlarged receive window absorbs the ~100 KB per-frame JPEG bursts a lossy AP delivers
        // in clumps; the default window turns transient congestion into stalled reads.
        var keepAlive: Int32 = 1
        setsockopt(
            newDescriptor, SOL_SOCKET, SO_KEEPALIVE, &keepAlive,
            socklen_t(MemoryLayout<Int32>.size))
        var keepIdle: Int32 = 10
        var keepInterval: Int32 = 5
        var keepCount: Int32 = 4
        #if canImport(Darwin)
            setsockopt(
                newDescriptor, Int32(IPPROTO_TCP), TCP_KEEPALIVE, &keepIdle,
                socklen_t(MemoryLayout<Int32>.size))
        #else
            setsockopt(
                newDescriptor, Int32(IPPROTO_TCP), TCP_KEEPIDLE, &keepIdle,
                socklen_t(MemoryLayout<Int32>.size))
        #endif
        setsockopt(
            newDescriptor, Int32(IPPROTO_TCP), TCP_KEEPINTVL, &keepInterval,
            socklen_t(MemoryLayout<Int32>.size))
        setsockopt(
            newDescriptor, Int32(IPPROTO_TCP), TCP_KEEPCNT, &keepCount,
            socklen_t(MemoryLayout<Int32>.size))
        var receiveBuffer: Int32 = 512 * 1024
        setsockopt(
            newDescriptor, SOL_SOCKET, SO_RCVBUF, &receiveBuffer,
            socklen_t(MemoryLayout<Int32>.size))

        let flags = fcntl(newDescriptor, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(newDescriptor, F_SETFL, flags | O_NONBLOCK)
        }

        let connectResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                connect(newDescriptor, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connectResult != 0 {
            let code = errno
            guard code == EINPROGRESS else {
                close()
                throw socketError(code, context: "\(label) connection")
            }
            try waitForDescriptor(
                newDescriptor, events: Int16(POLLOUT), label: "\(label) connection")

            var connectError: Int32 = 0
            var connectErrorLength = socklen_t(MemoryLayout<Int32>.size)
            guard
                getsockopt(newDescriptor, SOL_SOCKET, SO_ERROR, &connectError, &connectErrorLength)
                    == 0
            else {
                close()
                throw socketError(errno, context: "\(label) connection")
            }
            guard connectError == 0 else {
                close()
                throw socketError(connectError, context: "\(label) connection")
            }
        }
    }

    func close() {
        descriptorLock.lock()
        let descriptorToClose = descriptor
        descriptor = -1
        descriptorLock.unlock()

        if descriptorToClose >= 0 {
            shutdown(descriptorToClose, Int32(SHUT_RDWR))
            ioLock.lock()
            defer { ioLock.unlock() }
            #if canImport(Android)
                Android.close(descriptorToClose)
            #elseif canImport(Glibc)
                Glibc.close(descriptorToClose)
            #else
                Darwin.close(descriptorToClose)
            #endif
        }
    }

    func send(_ packet: PTPIPPacket) throws {
        ioLock.lock()
        defer { ioLock.unlock() }
        let descriptor = try currentDescriptor()
        let data = Data(packet.serializedBytes)
        #if canImport(Darwin)
            let sendFlags: Int32 = 0
        #else
            let sendFlags = Int32(MSG_NOSIGNAL)
        #endif
        var offset = 0
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            while offset < data.count {
                try waitForDescriptor(descriptor, events: Int16(POLLOUT), label: "\(label) send")
                let sent = platformSend(
                    descriptor, base.advanced(by: offset), data.count - offset, sendFlags)
                if sent > 0 {
                    offset += sent
                    continue
                }
                if sent == 0 {
                    throw PTPIPClientSessionError.connectionClosed
                }
                let code = errno
                if code == EINTR || code == EAGAIN || code == EWOULDBLOCK {
                    continue
                }
                throw socketError(code, context: "\(label) send")
            }
        }
    }

    /// Reads one length-prefixed PTP-IP packet, with the same framing guards as
    /// the iOS transport (8-byte header, 128 MiB payload ceiling).
    func readPacket() throws -> PTPIPPacket {
        ioLock.lock()
        defer { ioLock.unlock() }
        let descriptor = try currentDescriptor()
        let header = try readExact(descriptor, byteCount: 8)
        let headerBytes = Array(header)
        let length = ByteCoding.readUInt32LE(headerBytes, at: 0)
        guard length >= 8 && length <= 128 * 1024 * 1024 else {
            throw PTPIPClientSessionError.invalidPacketLength(length)
        }
        let payloadLength = Int(length) - 8
        let payload =
            payloadLength > 0 ? try readExact(descriptor, byteCount: payloadLength) : Data()
        // Built from the header we ALREADY parsed plus the payload, not by gluing the two back
        // together and asking the packet to parse them again. The round trip cost three extra
        // copies of a JPEG-sized payload on every frame, concatenate, re-parse, re-slice, to
        // recover a type code sitting two lines above. iOS deleted exactly this
        // (`ios/Runner/PTPIPTransport.swift`); the Android twin kept it.
        guard let type = PTPIPPacketType(rawValue: ByteCoding.readUInt32LE(headerBytes, at: 4))
        else {
            throw PTPIPClientSessionError.invalidPacketLength(length)
        }
        return PTPIPPacket(type: type, payload: payload)
    }

    /// One receive buffer for the life of the socket. See `readExact`.
    private static let receiveScratchCapacity = 256 * 1024
    private lazy var receiveScratch = [UInt8](
        repeating: 0, count: Self.receiveScratchCapacity)

    private func readExact(_ descriptor: Int32, byteCount: Int) throws -> Data {
        while readBuffer.availableCount < byteCount {
            try waitForDescriptor(descriptor, events: Int16(POLLIN), label: "\(label) receive")
            let remaining = byteCount - readBuffer.availableCount
            let maximumLength = min(max(remaining, 4096), Self.receiveScratchCapacity)
            // Reused, not reallocated. A fresh `[UInt8](repeating: 0, …)` per recv meant the
            // kernel was asked for bytes into a quarter-megabyte buffer that Swift had just
            // ZEROED; several times per frame, so tens of megabytes a second of pure memset in
            // the fetch path, plus the first-touch page faults that come with brand-new pages.
            // iOS keeps one scratch for the life of the socket; this is that.
            let received = receiveScratch.withUnsafeMutableBytes { rawBuffer in
                recv(descriptor, rawBuffer.baseAddress, maximumLength, 0)
            }
            if received > 0 {
                receiveScratch.withUnsafeBytes { rawBuffer in
                    readBuffer.append(
                        Data(bytes: rawBuffer.baseAddress!, count: received))
                }
                continue
            }
            if received == 0 {
                throw PTPIPClientSessionError.connectionClosed
            }
            let code = errno
            if code == EINTR || code == EAGAIN || code == EWOULDBLOCK {
                continue
            }
            throw socketError(code, context: "\(label) receive")
        }
        // SAFETY: the loop guarantees availableCount >= byteCount, so `take` cannot return nil.
        return readBuffer.take(byteCount)!
    }

    private func waitForDescriptor(_ descriptor: Int32, events: Int16, label: String) throws {
        // Loop rather than recurse on EINTR / spurious wakeups (same rationale
        // as the iOS twin: a signal storm must not grow the stack).
        while true {
            // The per-poll timeout below catches a link that has gone SILENT. It cannot catch a
            // link that trickles; a byte per poll re-arms it forever, and that is exactly how a
            // wedged write held the transaction gate (and the app's controls) for a whole
            // session. The armed deadline bounds the WHOLE transaction, like the iOS transport's
            // fifteen-second backstop; on breach the socket CLOSES, because bytes that arrive
            // after a breached transaction would desynchronize the next one.
            var pollBudget = Int32(min(timeoutMilliseconds, 30_000))
            if let deadline = transactionDeadlineNanos {
                let now = PTPIPClientSession.monotonicNanoseconds()
                guard deadline > now else {
                    // The transaction owner closes the channel after I/O unwinds.
                    throw PTPIPClientSessionError.timeout("\(label) transaction deadline")
                }
                let remainingMilliseconds = (deadline &- now) / 1_000_000
                pollBudget = Int32(min(UInt64(pollBudget), max(1, remainingMilliseconds)))
            }
            var pollDescriptor = pollfd(fd: descriptor, events: events, revents: 0)
            let result = poll(&pollDescriptor, 1, pollBudget)
            if result > 0 {
                if (pollDescriptor.revents & events) != 0 {
                    return
                }
                if (pollDescriptor.revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                    throw PTPIPClientSessionError.connectionClosed
                }
                continue
            }
            if result == 0 {
                throw PTPIPClientSessionError.timeout(label)
            }
            if errno == EINTR {
                continue
            }
            throw socketError(errno, context: label)
        }
    }

    private func platformSend(
        _ descriptor: Int32, _ base: UnsafeRawPointer, _ count: Int, _ flags: Int32
    ) -> Int {
        #if canImport(Android)
            Android.send(descriptor, base, count, flags)
        #elseif canImport(Glibc)
            Glibc.send(descriptor, base, count, flags)
        #else
            Darwin.send(descriptor, base, count, flags)
        #endif
    }

    private func storeDescriptor(_ descriptor: Int32) {
        descriptorLock.lock()
        self.descriptor = descriptor
        descriptorLock.unlock()
    }

    private func currentDescriptor() throws -> Int32 {
        descriptorLock.lock()
        defer { descriptorLock.unlock() }
        guard descriptor >= 0 else { throw PTPIPClientSessionError.connectionClosed }
        return descriptor
    }

    private func socketError(_ code: Int32, context: String) -> PTPIPClientSessionError {
        lastErrno = code
        if code == ECONNREFUSED {
            return .connectionFailed(
                "No PTP-IP service answered at \(host):\(port). Confirm the camera is in PC/remote network mode."
            )
        }
        return .connectionFailed("\(context) failed: \(String(cString: strerror(code)))")
    }
}
