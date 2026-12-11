import Foundation
import OpenCineCameraVocabulary

/// PTP-IP `Operation_Request` DataPhaseInfo values.
public enum PTPDataPhase: UInt32, Sendable {
    /// No data phase, or a data-IN operation accepted by the ZR.
    case noDataOrDataIn = 1

    /// Host-to-camera data phase.
    case dataOut = 2

    /// Canonical camera-to-host data phase.
    case dataIn = 3
}

/// PTP operation codes used by OpenZCine.
///
/// Case names mirror their libgphoto2 symbols (`PTP_OC_*` / `PTP_OC_NIKON_*` in `camlibs/ptp2/
/// ptp.h`); see OpenZCine `docs/nikon-mtp.md` for the sourcing policy. A code or rule taken from
/// the Nikon MTP specifications is cited as `Nikon MTP spec (<body>)`; what Nikon material is used
/// and never committed is stated in `docs/nikon/README.md`. Codes absent from libgphoto2 are tagged
/// `[ZR-only · verify-on-HW]` until confirmed against the camera.
public enum PTPOperationCode: UInt16, Sendable {
    // Session (PIMA 15740).
    case getDeviceInfo = 0x1001
    case openSession = 0x1002
    case closeSession = 0x1003

    // Storage + object browsing (PIMA 15740) — the Media page's clip listing/fetch path. The ZR's
    // movie format codes and large-clip (≥ 4 GiB) behaviour are unverified — [ZR · verify-on-HW].
    case getStorageIDs = 0x1004
    case getStorageInfo = 0x1005  // p1 storageID; data-in (capacity/free-space dataset)
    case getObjectHandles = 0x1007  // p1 storageID, p2 formatCode, p3 association; data-in
    case getObjectInfo = 0x1008  // p1 objectHandle; data-in (ObjectInfo dataset)
    case getThumb = 0x100A  // p1 objectHandle; data-in (embedded JPEG thumbnail)
    case deleteObject = 0x100B  // p1 objectHandle; no data. Protected objects are refused.
    case getPartialObject = 0x101B  // p1 objectHandle, p2 offset, p3 maxBytes; data-in
    case getObjectPropValue = 0x9803  // p1 objectHandle, p2 objectPropCode; data-in
    case setObjectPropValue = 0x9804  // p1 objectHandle, p2 objectPropCode; data-out
    case getDevicePropDesc = 0x1014
    case getDevicePropValue = 0x1015
    // Returns the *valid* (card-present) StorageIDs. Standard GetStorageIDs reports placeholder
    // per-slot IDs even with a card inserted, and GetStorageInfo rejects those.
    case getVendorStorageIDs = 0x9209
    /// `PTP_OC_NIKON_GetObjectSize`: p1 objectHandle; data-in UINT64 size. [VERIFY-ON-HW]
    case getObjectSize = 0x9421
    /// `PTP_OC_NIKON_GetPartialObjectEx`: p1 handle, p2/p3 offset low/high, p4/p5 maximum bytes
    /// low/high; data-in. [VERIFY-ON-HW]
    case getPartialObjectEx = 0x9431

    // Pairing + session mode. [ZR-only · verify-on-HW]
    case getPairingInfo = 0x952B
    case confirmPairing = 0x935A
    case changeApplicationMode = 0x9435
    // p1 0 PC-camera mode / 1 remote mode. Over USB the ZR boots into
    // PC-camera mode and denies vendor app-control until remote mode is set;
    // Wi-Fi smart-device sessions arrive already trusted. [verify-on-HW]
    case changeCameraMode = 0x90C2

    // Properties. 2-byte `0xDxxx` props use the standard PIMA 15740 ops (0x1015/0x1016); the `Ex`
    // ops serve the 4-byte `0x0001_Dxxx` extended props. Ex-writing a 2-byte recording-format
    // property makes the ZR close the connection — those must go through 0x1016.
    /// Early Z bodies vendor property discovery (2-byte codes). Prefer `getVendorCodes` when present.
    case getVendorPropCodes = 0x90CA
    case getVendorCodes = 0x9439
    case getDevicePropDescEx = 0x943A
    case getDevicePropValueEx = 0x943B
    case setDevicePropValueEx = 0x943C
    case setDevicePropValue = 0x1016

    // Still capture (card / SDRAM / media destination). Cross-body Z-series.
    /// PIMA still capture to card (`PTP_OC_InitiateCapture`).
    case initiateCapture = 0x100E
    /// Vendor still capture with destination parameter (`PTP_OC_NIKON_InitiateCaptureRecInMedia`).
    case initiateCaptureRecInMedia = 0x9207
    /// Vendor still capture buffered in camera SDRAM for host pull.
    case initiateCaptureRecInSdram = 0x90C0
    /// AF then capture into SDRAM.
    case afAndCaptureRecInSdram = 0x90CB
    /// Ends bulb / open capture started via media capture path.
    case terminateCapture = 0x920C
    /// Interval / focus-shift / open capture start. [VERIFY-ON-HW]
    case initiateOpenCaptureV = 0x9445
    /// Interval / focus-shift / open capture stop. [VERIFY-ON-HW]
    case terminateOpenCaptureV = 0x9446
    /// Open-capture status dataset. [VERIFY-ON-HW]
    case getOpenCaptureInfo = 0x9447

    // Live view, record, AF.
    case startLiveView = 0x9201
    case endLiveView = 0x9202
    case startMovieRecInCard = 0x920A  // no parameters, no data phase
    case endMovieRec = 0x920B  // no parameters, no data phase
    case getLiveViewImageEx = 0x9428
    /// UINT32 largest LiveViewObject for the current size and compression; no parameters.
    /// Nikon MTP spec (ZR). Read only by the capability scan.
    case getLiveViewCompressedSize = 0x9423
    case changeAfArea = 0x9205  // p1 x, p2 y — moves the live-view AF area
    case afDrive = 0x90C1
    case afDriveCancel = 0x9206
    case mfDrive = 0x9204
    /// Starts or stops a power zoom lens (Nikon MTP spec): p1 1 start / 0 stop, p2 1 wide /
    /// 2 tele, p3 speed 0 to 10. No data phase. OK whenever a PZ lens is mounted, moving or not.
    case powerZoomDrive = 0x9464
    case endTracking = 0x9425  // [ZR-only · verify-on-HW]
    case changeAELock = 0x9426
    case deviceReady = 0x90C8
    case getEvent = 0x90C7
    case getEventEx = 0x941C
    /// One Picture Control's DataSet: p1 item, p2 0 current / 1 default, p3 0 photo / 1 video
    /// menu (Nikon MTP spec, ZR). Older bodies (Z6, Z6II, Z fc) have only this one.
    case getPicCtrlData = 0x90CC
    /// Every registered Picture Control at once: p1 0xFFFFFFFF, p2 0 photo / 1 video menu
    /// (Nikon MTP spec, ZR).
    case getPicCtrlDataList = 0x9443
}

/// Vendor PTP device-property codes referenced by the core.
///
/// Same sourcing rule as `PTPOperationCode`: case names mirror the `PTP_DPC_*` /
/// `PTP_DPC_NIKON_*` symbols in libgphoto2 `ptp.h`. Where libgphoto2 carries a code but no value
/// table, the value encoding is app-decoded and verify-on-HW; codes absent from libgphoto2
/// entirely are tagged `[ZR-only · verify-on-HW]`.
public enum PTPPropertyCode: UInt32, Sendable {
    // Live view + record state.
    case liveViewProhibitionCondition = 0xD1A4
    case liveViewImageSize = 0xD1AC
    case liveViewImageCompression = 0xD1BC
    /// Focus Punch (`NikonFocusPunch`): UINT16 enumeration, the camera magnifier's zoom-area width;
    /// 0 is the entire display. Values differ per body and display (Nikon MTP spec).
    case liveViewZoomArea = 0xD1BD
    case movieRecProhibitionCondition = 0xD0A4
    case movieRecordScreenSize = 0xD0A0
    case movieFileType = 0xD0AF

    // Exposure.
    /// Stills ISO write (UINT32). Read confirmation arrives via `isoControlSensitivity`.
    case exposureIndexEx = 0xD0B4
    case isoControlSensitivity = 0xD0B5
    /// Movie ISO auto/manual control (libgphoto2 `PTP_DPC_NIKON_MovISOAutoControl`).
    /// UINT8 On/Off — independent of exposure-program Auto (0x500E). MAID: MovieISOControl bool.
    case movieISOAutoControl = 0xD0AD
    /// Movie exposure index / video ISO write (libgphoto2 `PTP_DPC_NIKON_MovieISO` / design docs).
    /// UINT32. Rejected on R3D NE — dual-base uses `movieISOSensitivity` instead.
    case movieExposureIndex = 0xD1AA
    case movieBaseISO = 0x0001_D09D  // [ZR-only · verify-on-HW]
    /// Dual-base working video ISO (ZR). Range follows Low/High base circuit.
    case movieISOSensitivity = 0x0001_D09E  // [ZR-only · verify-on-HW]
    case movieShutterMode = 0x0001_D074  // UINT8: 1 speed, 2 angle [ZR-only · verify-on-HW]
    case movieTVLockSetting = 0x0001_D00F  // movie shutter speed/angle lock
    /// Video menu Hi-Res Zoom (UINT8: 0 off, 1 on). Not settable during a take; refused in some
    /// formats (Nikon MTP spec).
    case hiResZoom = 0x0001_D033
    case movieShutterSpeed = 0xD1A8
    case movieShutterAngle = 0x0001_D075  // [ZR-only · verify-on-HW]
    case movieFNumber = 0xD1A9

    // White balance. The WB fine-tune ("tint") block is one property per WB mode; libgphoto2 has
    // the codes but no value tables, so the tint encoding is app-decoded. [verify-on-HW]
    case movieWhiteBalance = 0xD23A
    case movieWBColorTemp = 0xD21A
    case movieWbTuneAuto = 0xD212
    case movieWbTuneIncandescent = 0xD213
    case movieWbTuneFluorescent = 0xD215
    case movieWbTuneSunny = 0xD216
    case movieWbTuneCloudy = 0xD218
    case movieWbTuneShade = 0xD219
    case movieWbTuneColorTemp = 0xD21B
    case movieWbTuneNatural = 0xD23C

    // Body + lens status.
    case batteryLevel = 0x5001  // ZR reports only 1/20/40/60/80/100 — a 5-bar gauge
    case focalLength = 0x5008
    case exposureProgramMode = 0x500E  // read-only MODE-tile poll; the dial owns it [verify-on-HW]
    // The body's wall clock, PTP string "YYYYMMDDThhmmss". Read at bootstrap and written once per
    // session when drifted — see `CameraClockSync` for the whole policy.
    case dateTime = 0x5011
    case lensID = 0xD0E0
    /// Mounted Z lens facts (UINT64 bitfield, read-only, Nikon MTP spec): bit 8 power zoom.
    case lensTypeML = 0xD0E7
    case lensFocalMin = 0xD0E3
    case lensFocalMax = 0xD0E4
    case lensApertureMin = 0xD0E5
    /// Maximum aperture at the tele end (UINT16, ×100) (Nikon MTP spec, ZR).
    case lensApertureMax = 0xD0E6
    /// 0 = no lens or a non-CPU lens, 1 = CPU lens (UINT8) (Nikon MTP spec, ZR).
    case lensSort = 0xD0E1
    case acPower = 0xD101  // non-zero on external/USB power; drives the charging indicator
    /// Exposure indicator readout (INT8, 1/6 EV steps, ±60 == ±10 EV). Read-only.
    case exposureIndicateStatus = 0xD1B1
    /// Exposure indicator lit state (UINT8: 0 on, 1 off) — the readout is undefined while off.
    case exposureIndicateLightup = 0xD1B3
    // Aggregate warning bitfield. Bit positions are runtime-enumerated by the body — the overheat
    // bit is decoded behind the `CameraWarningStatus` verify-on-HW seam (TEMP tile + thermal
    // live-view step-down), not a guessed constant.
    case warningStatus = 0xD102

    // Movie AF. Value tables are app-decoded (no libgphoto2 config.c tables). [verify-on-HW]
    case movieFocusMode = 0xD1FA
    case movieFocusMeteringMode = 0xD1F8  // libgphoto2 names this `MovieAfAreaMode`
    case afSubjectDetection = 0x0001_D005
    case movieAFSubjectDetection = 0x0001_D006
    // Movie AF speed and tracking (custom settings). Nikon MTP spec: same codes, types and ranges
    // on every Z body; none can be written during video recording. See `NikonMovieAutofocus`.
    case movieAFSpeed = 0xD17C  // INT8 range: -5 slow to +5 fast, default 0
    case movieAFSpeedWhenToApply = 0xD17D  // UINT8: 0 always, 1 only while recording
    case movieAFTrackingSensitivity = 0xD17E  // UINT8 range: 1 high to 7 low, default 4

    // Audio + stabilisation. Value tables are app-decoded. [verify-on-HW]
    case movMicrophone = 0xD0A2
    case movRecordMicrophoneLevelValue = 0xD0A8
    case movWindNoiseReduction = 0xD0AA
    case movieAttenuator = 0xD23D
    case audioInputSelection = 0x0001_D04D  // 1 mic, 2 line [ZR-only · verify-on-HW]
    case movie32BitFloatAudioRecording = 0x0001_D065  // 0/1 [ZR-only · verify-on-HW]
    case movieAudioInputSensitivity = 0x0001_D070  // 0xFF auto, 1…20 [ZR-only · verify-on-HW]
    case gridDisplay = 0xD16C  // viewfinder framing grid on/off [verify-on-HW]
    case electronicVR = 0xD314
    case electronicFrontCurtainShutter = 0xD20D  // stills-only; not polled
    case movieVibrationReduction = 0xD1F9

    // Timecode: the video recording menu's "Time codes". Nikon MTP spec (ZR, Z9, Z8, Z6III, Zf and
    // the older Z bodies except the Z50); none can be set during video recording, and the last
    // three are refused while recording timecode is off. See `NikonTimecodeSettings`.
    case recordTimeCodes = 0xD1FB  // UINT8: 0 off, 1 on, 2 on with HDMI output
    case countUpMethod = 0xD1FC  // UINT8: 0 Rec Run, 1 Free Run
    case timeCodeOrigin = 0xD1FD  // AUINT8 [mode, hour, minute, second, frame]
    case dropFrame = 0xD1FE  // UINT8: 0 off, 1 on

    // Still / photo-mode controls (cross-body Z-series). Polled when
    // `LiveViewSelector` reports photo mode; movie-path props stay preferred in video.
    /// Photo vs video live-view selector (`PTP_DPC_NIKON_LiveViewSelector`). UINT8: 0 photo, 1 video.
    case liveViewSelector = 0xD1A6
    /// Early Z bodies application-mode property (UINT8). Prefer op `changeApplicationMode` when present.
    case applicationMode = 0xD1F0
    case imageSize = 0x5003
    case compressionSetting = 0x5004
    case whiteBalance = 0x5005
    case fNumber = 0x5007
    case focusMode = 0x500A
    case exposureMeteringMode = 0x500B
    case flashMode = 0x500C
    case exposureTime = 0x500D
    case exposureIndex = 0x500F
    case exposureBiasCompensation = 0x5010
    /// Video exposure compensation (`MovieExposureBiasCompensation`, INT16 EV x 1000, +3 to -3 EV).
    /// Photo uses 0x5010; the ZR refuses each on the other side (Nikon MTP spec (ZR)).
    case movieExposureBiasCompensation = 0xD1AB
    /// The body's exposure step (`ExposureEVStep`, UINT8): 2 = 1/3, 3 = 1/2, 6 = 1 step with 1/3
    /// step compensation (Nikon MTP spec (ZR)).
    case exposureEVStep = 0xD056
    /// Release / drive mode (`PTP_DPC_StillCaptureMode`).
    case stillCaptureMode = 0x5013
    case burstNumber = 0x5018
    /// The stills AF-area mode on first-generation bodies (Z 5, Z 6, Z 7, Z 50), the standard
    /// `FocusMeteringMode` (UINT16). Later bodies use `stillFocusMeteringMode` (0xD05D) instead.
    case focusMeteringMode = 0x501C
    case stillFocusMode = 0xD061
    case stillFocusMeteringMode = 0xD05D
    case stillISOAutoControl = 0xD054
    case stillShutterSpeed = 0xD100
    case recordingMedia = 0xD10B
    case rawCompressionType = 0xD016
    /// Frames recordable to the card (`ExposureRemaining`, UINT32). Photo top-bar counter.
    case userMode = 0xD0FC
    case exposureRemaining = 0xD1F1
    /// Card slot the body writes stills to (`PrimarySlot`, the menu's primary slot selection).
    /// Values follow the descriptor's enumeration order, slot 1 first. [verify-on-HW]
    case primarySlot = 0xD156
    /// Card slot the body is writing now (`ActiveSlot`). [verify-on-HW]
    case activeSlot = 0xD1F2
    // Open capture: the body's own focus shift and interval timer runs (InitiateOpenCaptureV
    // 0x9445). Nikon MTP spec (ZR, Z9, Z8, Z6III, Zf, Z5II, Z50II). See `NikonOpenCapture`.
    case specialShootingMode = 0x0001_D002  // UINT8 read-only: 0 off, 1 interval, 2 focus shift
    // Long exposures (#459). Nikon MTP spec (ZR, Z9, Z8, Z6III, Zf, Z5II, Z50II, Z6II, Z7II, Z30,
    // Zfc). The body raises DevicePropChanged for the countdown only while such a frame runs.
    case extendedShutterSpeedsManual = 0xD16E  // UINT8: 0 off, 1 on (speeds past 30 s in M)
    case remainingExposureTime = 0xD0BE  // UINT16 read-only: seconds left, 0 to 900
    /// Card slot the body records video to (`MovieRecordDestination`, UINT8: 1 slot 1, 2 slot 2;
    /// Get/Set, not settable while recording). Nikon MTP spec (ZR, Z9, Z8, Z6III, Zf, Z5II).
    /// [verify-on-HW]
    case movieRecordDestination = 0xD0A3
    /// Photo image area (`CaptureAreaCrop`, UINT8) — FX/DX/1:1/16:9 sensor crop.
    case captureAreaCrop = 0xD030
    case activePicCtrlItem = 0xD200
    /// The video menu's Picture Control (UINT16): the photo values plus 100 = Same as photo.
    /// ZR refuses it with N-Log or HLG tone and in R3D NE (Nikon MTP spec, ZR).
    case movieActivePicCtrlItem = 0xD237
    // Stills WB colour temperature + per-mode fine-tune pads (photo WB popup parity with
    // the movie popup; same 13×13 tune-grid encoding). [verify-on-HW]
    case wbTuneAuto = 0xD017
    case wbTuneIncandescent = 0xD018
    case wbTuneFluorescent = 0xD019
    case wbTuneSunny = 0xD01A
    case wbTuneFlash = 0xD01B
    case wbTuneCloudy = 0xD01C
    case wbTuneShade = 0xD01D
    case wbColorTemp = 0xD01E
    case wbTuneColorTemp = 0xD150
    case wbTuneNatural = 0xD15E
    /// Stills tone mode (UINT8): the existing integration names 0 SDR and 2 HLG.
    /// Missing or unknown readback does not establish the preview signal calibration.
    case stillToneMode = 0x0001_D01C

    // Movie tone mode (SDR / HLG / N-Log), one property per codec family. Names follow libgphoto2
    // `ptp.h`; value tables are hardware-read (see `NikonMovieToneCapability`).
    case movieProResToneMode = 0x0001_D000
    case movieH265ToneMode = 0x0001_D001
    case movieNRawToneMode = 0x0001_D028
    /// libgphoto2 also names this code `MovieQualityNRaw`; the ZR descriptor decides.
    case movieProResRawToneMode = 0x0001_D029
}

/// PTP response codes used by the app.
public enum PTPResponseCode: UInt16, Sendable {
    case ok = 0x2001
    // Over USB, ImageCaptureCore holds the PTP session itself, so the app's own OpenSession can
    // return this — the session is usable; the open didn't fail.
    case sessionAlreadyOpen = 0x201E
    /// Device_Busy: acquisition or AF is running. The only refusal worth retrying.
    case deviceBusy = 0x2019
    /// Access_Denied: the camera's current state forbids the operation, or the property is Get
    /// only (Nikon MTP spec). It never means busy, so a caller does not retry it.
    case accessDenied = 0x200F
    /// Store_Not_Available: the card is missing or initialising, or the battery is exhausted.
    case storeNotAvailable = 0x2013
    /// DeviceProp_Not_Supported: also the answer to a 4-byte code sent through a 2-byte op.
    case devicePropNotSupported = 0x200A
    /// Invalid_DeviceProp_Format: the written value has the wrong size or type.
    case invalidDevicePropFormat = 0x201B
    /// Invalid_DeviceProp_Value: the body does not accept the written value.
    case invalidDevicePropValue = 0x201C
    // Vendor status codes (names mirror their libgphoto2 `PTP_RC_NIKON_*` symbols). Kept
    // named rather than folding into `.unknown` so a state-based refusal stays diagnosable —
    // `invalidStatus` and `notLiveView` are the two answers a focus drive gives when the
    // camera's mode/state doesn't permit it.
    case hardwareError = 0xA001
    case outOfFocus = 0xA002
    case changeCameraModeFailed = 0xA003
    case invalidStatus = 0xA004
    case shutterSpeedBulb = 0xA008
    case cameraModeNotAdjustFnumber = 0xA00A
    case notLiveView = 0xA00B
    // Manual-focus drive answers on the readiness poll: the drive hit the travel end, or
    // the requested amount was below what the lens can move.
    case mfDriveStepEnd = 0xA00C
    case mfDriveStepInsufficiency = 0xA00E
    case noFullHDPresent = 0xA00F
    case storeError = 0xA021
    case storeUnformatted = 0xA022
    case bulbReleaseBusy = 0xA200
    case silentReleaseBusy = 0xA201
    case movieFrameReleaseBusy = 0xA202
    case shutterSpeedTime = 0xA204
    case unknown = 0xFFFF
}

/// Whether the on-feed focus dial can drive the lens in the body's current focus mode.
///
/// One rule for both shells: the shells had the mode test inline and could only express
/// show-or-hide, which meant AF-F offered a dial that silently did nothing.
public enum MFDriveEligibility: Equatable, Sendable {
    /// Not offered. No focus mode read yet, or the body is in **MF**, where the lens ring owns
    /// focus and the dial would be a second, competing control.
    case unavailable
    /// Offered but inert, and drawn as such. **AF-F** is full-time servo AF: the body re-focuses
    /// continuously, so a drive is overridden as fast as it lands. Showing a live dial there reads
    /// as a broken dial rather than as the wrong mode for one.
    case blockedByContinuousAF
    /// Drivable — **AF-S** and **AF-C** hold focus between acquisitions, so a pull sticks.
    case drivable

    /// Resolves eligibility from the body's reported movie/stills focus mode.
    ///
    /// Refusals are NOT a factor here: `Device_Busy` (STM lens still initialising) and
    /// `Access_Denied` (AF still settling) are always transient, so nothing about a refusal makes
    /// a lens undrivable and this never latches.
    public static func resolve(focusMode: String?) -> MFDriveEligibility {
        guard let focusMode else { return .unavailable }
        switch focusMode {
        case "MF": return .unavailable
        case "AF-F": return .blockedByContinuousAF
        default: return .drivable
        }
    }
}

/// How long a focus-by-wire drive may keep the single camera command channel.
///
/// A drive refusal is ALWAYS transient — `Device_Busy` is the stepping-motor lens still
/// initialising, `Access_Denied` is autofocus still settling — so the drive retries and the dial
/// is never hidden. What it must never do is budget those retries by ITERATION COUNT: one drive
/// costs an activation plus a readiness poll loop, so "16 retries" quietly becomes tens of seconds
/// of channel ownership. While that runs the body answers `Device_Busy` to `ChangeAfArea` too, so
/// the operator gets a dead focus dial *and* dead tap-to-focus until a shutter release settles the
/// body — the exact shape of the Z6III report. Both budgets are therefore WALL CLOCK, and an
/// interactive AF tap pre-empts an in-flight drive rather than queueing behind it.
///
/// Mirrored in Kotlin by `MFDriveController` (same numbers, same rule).
public enum MFDriveChannelBudget: Sendable {
    /// Readiness polls inside ONE drive before it stops waiting and frees the channel.
    /// Exhausting this is not success: the body may still be driving, and callers abort that
    /// in-flight move so `ChangeAfArea` is not left answering busy until a half-press (#272).
    public static let readinessPollLimit = 12
    public static let readinessPollIntervalSeconds = 0.12

    /// `DeviceReady` polls after an abort (`AfDriveCancel`), or after a busy `ChangeAfArea`, until
    /// the body stops answering busy. A drive whose completion nobody reads back is how the
    /// Z6III left `ChangeAfArea` busy until a body half-press, release or zoom-ring nudge (ZT-02).
    /// [verify-on-HW: that the read-back, not only the cancel, is what frees the body]
    public static let settlePollLimit = 8

    /// Wall clock a run of refusal retries may keep retrying before it gives up and frees the
    /// channel. Deliberately shorter than one drive's poll ceiling.
    public static let refusalRetrySeconds = 1.2
    public static let refusalRetryIntervalSeconds = 0.08

    /// Whether a refusal run that began `elapsedSeconds` ago may retry once more.
    public static func shouldRetryRefusal(elapsedSeconds: Double) -> Bool {
        elapsedSeconds < refusalRetrySeconds
    }

    /// Worst-case seconds one drag's drive can own the command channel — the bound that keeps
    /// tap-to-focus alive without a shutter release.
    public static var worstCaseChannelSeconds: Double {
        Double(readinessPollLimit + settlePollLimit) * readinessPollIntervalSeconds
            + refusalRetrySeconds
    }
}

/// Builds the payload for a PTP-IP `Operation_Request` packet.
public struct PTPOperationRequest: Equatable, Sendable {
    public init(
        dataPhase: PTPDataPhase,
        operationCode: PTPOperationCode,
        transactionID: UInt32,
        parameters: [UInt32] = []
    ) {
        self.dataPhase = dataPhase
        self.operationCode = operationCode
        self.transactionID = transactionID
        self.parameters = parameters
    }

    public let dataPhase: PTPDataPhase
    public let operationCode: PTPOperationCode
    public let transactionID: UInt32
    public let parameters: [UInt32]

    public var payloadBytes: [UInt8] {
        var bytes = ByteCoding.uint32LE(dataPhase.rawValue)
        bytes += ByteCoding.uint16LE(operationCode.rawValue)
        bytes += ByteCoding.uint32LE(transactionID)
        for parameter in parameters {
            bytes += ByteCoding.uint32LE(parameter)
        }
        return bytes
    }
}

/// Parsed PTP-IP `Operation_Response` payload.
public struct PTPOperationResponse: Equatable, Sendable {
    public init(payloadBytes bytes: [UInt8]) throws {
        guard bytes.count >= 6 else {
            throw PTPOperationResponseError.shortPayload(actualLength: bytes.count)
        }
        rawResponseCode = ByteCoding.readUInt16LE(bytes, at: 0)
        responseCode = PTPResponseCode(rawValue: rawResponseCode) ?? .unknown
        transactionID = ByteCoding.readUInt32LE(bytes, at: 2)

        var parsedParameters: [UInt32] = []
        var offset = 6
        while offset + 4 <= bytes.count {
            parsedParameters.append(ByteCoding.readUInt32LE(bytes, at: offset))
            offset += 4
        }
        parameters = parsedParameters
    }

    public let responseCode: PTPResponseCode
    /// The exact wire value, kept even when it isn't a known `PTPResponseCode` — so an
    /// unanticipated refusal (e.g. a state-based rejection) stays diagnosable in a report.
    public let rawResponseCode: UInt16
    public let transactionID: UInt32
    public let parameters: [UInt32]
}

public enum PTPOperationResponseError: LocalizedError, Equatable, Sendable {
    case shortPayload(actualLength: Int)

    public var errorDescription: String? {
        switch self {
        case .shortPayload(let actualLength):
            "PTP operation response payload was too short (\(actualLength) bytes)."
        }
    }
}

/// Data-phase payload helpers for `SetDevicePropValueEx` and similar operations.
public enum PTPDataPayloads {
    public static func startData(transactionID: UInt32, totalLength: UInt64) -> [UInt8] {
        ByteCoding.uint32LE(transactionID) + ByteCoding.uint64LE(totalLength)
    }

    public static func endData(transactionID: UInt32, data: Data) -> [UInt8] {
        ByteCoding.uint32LE(transactionID) + Array(data)
    }
}

/// Parsed MTP `GetStorageInfo` dataset.
///
/// Layout per PIMA 15740 / libgphoto2 `ptp_unpack_SI` (offsets in bytes):
/// - `StorageType` u16 @ 0, `FilesystemType` u16 @ 2, `AccessCapability` u16 @ 4
/// - `StorageMaxCapacity` u64 @ 6 — total bytes on the volume
/// - `FreeSpaceInBytes` u64 @ 14 — free bytes
/// - `FreeSpaceInImages` u32 @ 22, then description + volume label strings
///
/// HW verify: log raw `StorageMaxCapacity` and `FreeSpaceInBytes` from `GetStorageInfo` (0x1005).
public struct PTPStorageInfo: Equatable, Sendable {
    /// PTP sentinel when total capacity is unknown (`0xFFFFFFFF` in a UINT64 field).
    public static let unknownCapacityBytes: UInt64 = 0xFFFF_FFFF_FFFF_FFFF

    /// Total capacity of the storage volume in bytes (`StorageMaxCapacity` @ offset 6).
    public let totalCapacityBytes: UInt64
    /// Free space in bytes (`FreeSpaceInBytes` @ offset 14).
    public let freeSpaceBytes: UInt64

    /// Frames this card alone can still hold at the current image settings (`FreeSpaceInImages`
    /// @ offset 22); nil when the dataset stops before it or reports the `0xFFFFFFFF` sentinel.
    public let freeSpaceInImages: Int?

    public init(totalCapacityBytes: UInt64, freeSpaceBytes: UInt64, freeSpaceInImages: Int? = nil) {
        self.totalCapacityBytes = totalCapacityBytes
        self.freeSpaceBytes = freeSpaceBytes
        self.freeSpaceInImages = freeSpaceInImages
    }

    /// The shared storage readout (A5-11); nil when free space exceeds a known capacity.
    public var readout: StorageReadout? {
        guard totalCapacityBytes == 0 || freeSpaceBytes <= totalCapacityBytes else { return nil }
        return StorageReadout(freeBytes: freeSpaceBytes, totalBytes: totalCapacityBytes)
    }

    /// Parses a raw `GetStorageInfo` dataset. Returns nil when the payload is too short.
    public init?(_ bytes: [UInt8]) {
        guard bytes.count >= 22 else { return nil }
        let maxCapacity = ByteCoding.readUInt64LE(bytes, at: 6)
        let freeSpace = ByteCoding.readUInt64LE(bytes, at: 14)
        totalCapacityBytes = maxCapacity == Self.unknownCapacityBytes ? 0 : maxCapacity
        freeSpaceBytes = freeSpace
        let images = bytes.count >= 26 ? ByteCoding.readUInt32LE(bytes, at: 22) : 0xFFFF_FFFF
        freeSpaceInImages = images == 0xFFFF_FFFF ? nil : Int(images)
    }

    /// Whole gigabytes using decimal GB (1 GB = 1e9 bytes), matching camera UI conventions.
    public static func decimalGigabytes(from bytes: UInt64) -> Int {
        Int(bytes / 1_000_000_000)
    }

    /// Free space in whole decimal gigabytes.
    public var gigabytesFree: Int {
        Self.decimalGigabytes(from: freeSpaceBytes)
    }

    /// Total capacity in whole decimal gigabytes. 0 when the camera reports unknown capacity.
    public var gigabytesTotal: Int {
        guard totalCapacityBytes > 0 else { return 0 }
        return Self.decimalGigabytes(from: totalCapacityBytes)
    }

    /// Used space in whole decimal gigabytes. 0 when total is unknown or free exceeds total.
    public var gigabytesUsed: Int {
        guard totalCapacityBytes >= freeSpaceBytes else { return 0 }
        return Self.decimalGigabytes(from: totalCapacityBytes - freeSpaceBytes)
    }

    /// Percentage of total capacity that is free (0–100). 0 when total capacity is unknown.
    public var percentFree: Int {
        guard totalCapacityBytes > 0, freeSpaceBytes <= totalCapacityBytes else { return 0 }
        return Int((Double(freeSpaceBytes) / Double(totalCapacityBytes)) * 100)
    }
}

/// Parses a `GetStorageIDs` dataset — a PTP `UINT32` array: a 4-byte element count followed by that
/// many 4-byte storage IDs.
public enum PTPStorageIDs {
    public static func parse(_ bytes: [UInt8]) -> [UInt32] {
        guard bytes.count >= 4 else { return [] }
        // Clamp the declared count to what the payload can actually hold before reserving, so a
        // malformed dataset claiming billions of IDs can't drive a huge allocation.
        let declaredCount = Int(ByteCoding.readUInt32LE(bytes, at: 0))
        let availableCount = (bytes.count - 4) / 4
        let count = min(declaredCount, availableCount)
        var ids: [UInt32] = []
        ids.reserveCapacity(count)
        var offset = 4
        for _ in 0..<count {
            ids.append(ByteCoding.readUInt32LE(bytes, at: offset))
            offset += 4
        }
        return ids
    }
}

/// Parsed PTP `GetObjectInfo` (0x1008) dataset — the metadata for one stored object (clip or still).
///
/// Standard PTP/MTP ObjectInfo layout (PIMA 15740 §5.3.1): a 52-byte fixed prefix followed by four
/// PTP strings (filename, capture date, modification date, keywords). Only the fields the Media page
/// needs are surfaced; the thumbnail/association fields in the prefix are skipped. The ZR's exact
/// ObjectFormat code for movies is unverified, so `isMovie` is best-effort — [ZR · verify-on-HW].
public struct PTPObjectInfo: Equatable, Sendable {
    /// Owning storage volume.
    public let storageID: UInt32
    /// Object format code (OFC) — standard PTP/MTP object-format codes (PIMA 15740 / libgphoto2).
    public let objectFormat: UInt16
    /// On-card size in bytes. PTP's `ObjectCompressedSize` is UINT32, so clips ≥ 4 GiB report a
    /// truncated size here. When large-clip support is needed, fetch the true size with NIKON
    /// `GetObjectSize 0x9421` (64-bit) and read with `GetPartialObjectEx 0x9431`.
    // ponytail: 32-bit size/offset is enough for the first cut; upgrade to 0x9421/0x9431 only when
    // real ZR clips exceed 4 GiB.
    public let compressedSize: UInt32
    /// Full-image pixel width (0 when the camera omits it).
    public let imagePixWidth: UInt32
    /// Full-image pixel height (0 when the camera omits it).
    public let imagePixHeight: UInt32
    /// Object filename, e.g. `C0001.MOV`.
    public let filename: String
    /// PTP date-time string (`YYYYMMDDThhmmss`); empty when the camera omits it.
    public let captureDate: String

    /// Parses a raw `GetObjectInfo` dataset. Throws `PTPObjectInfoError.truncatedDataset` when the
    /// buffer is shorter than the layout requires.
    public init(_ data: Data) throws {
        var reader = PTPObjectInfoReader(data: data)
        storageID = try reader.readUInt32()  // @0  StorageID
        objectFormat = try reader.readUInt16()  // @4  ObjectFormat
        try reader.skip(byteCount: 2)  // @6  ProtectionStatus
        compressedSize = try reader.readUInt32()  // @8  ObjectCompressedSize
        try reader.skip(byteCount: 2)  // @12 ThumbFormat
        try reader.skip(byteCount: 4)  // @14 ThumbCompressedSize
        try reader.skip(byteCount: 4)  // @18 ThumbPixWidth
        try reader.skip(byteCount: 4)  // @22 ThumbPixHeight
        imagePixWidth = try reader.readUInt32()  // @26 ImagePixWidth
        imagePixHeight = try reader.readUInt32()  // @30 ImagePixHeight
        try reader.skip(byteCount: 4)  // @34 ImageBitDepth
        try reader.skip(byteCount: 4)  // @38 ParentObject
        try reader.skip(byteCount: 2)  // @42 AssociationType
        try reader.skip(byteCount: 4)  // @44 AssociationDesc
        try reader.skip(byteCount: 4)  // @48 SequenceNumber
        filename = try reader.readString()  // @52 Filename
        captureDate = try reader.readString()  // CaptureDate
    }

    /// True for `.r3d` cinema masters listed alongside proxy MP4/MOV clips on ZR cards.
    public var isR3D: Bool {
        MediaClipFilename.isR3D(filename)
    }

    /// True for RAW video masters: R3D NE and N-RAW, by extension or by the Nikon object format
    /// codes 0xB202 (R3D NE) and 0xB201 (NEV) (Nikon MTP spec (ZR), object formats).
    public var isRawVideoMaster: Bool {
        MediaClipFilename.isRawVideoMaster(filename) || [0xB201, 0xB202].contains(objectFormat)
    }

    /// Best-effort movie classification by object-format code or filename extension. The ZR's actual
    /// movie OFC is unverified, so we accept the standard movie OFCs *and* fall back to the file
    /// extension. [ZR · verify-on-HW]
    public var isMovie: Bool {
        // Standard PTP movie object-format codes: AVI/MPEG/ASF/QT, plus MTP MP4.
        let movieFormats: Set<UInt16> = [0x300A, 0x300B, 0x300C, 0x300D, 0xB982]
        if movieFormats.contains(objectFormat) { return true }
        let ext = (filename as NSString).pathExtension.lowercased()
        return ["mov", "mp4", "avi", "m4v"].contains(ext)
    }

    /// Best-effort still-image classification by PTP object-format code or filename extension.
    /// Standard still OFCs follow PIMA 15740 / libgphoto2 `PTP_OFC_*`; Nikon NEF/NRW/HEIF may use
    /// vendor codes on hardware — extension fallback covers those until [ZR · verify-on-HW].
    public var isStillImage: Bool {
        if isMovie || isRawVideoMaster { return false }
        // Standard PTP still formats (EXIF JPEG, TIFF, DNG, PNG, JP2) plus common vendor HEIF.
        let stillFormats: Set<UInt16> = [
            0x3801,  // EXIF JPEG
            0x3802,  // TIFF EP
            0x3808,  // JFIF
            0x380B,  // PNG
            0x380D,  // TIFF
            0x380F,  // JP2
            0x3810,  // JPX
            0x3811,  // DNG
            0xB110,  // Sony HEIF (some bodies; harmless if ZR uses another code)
        ]
        if stillFormats.contains(objectFormat) { return true }
        return MediaClipFilename.isPhoto(filename)
    }

    /// Objects indexed by the Media library: movies, stills, and RAW video masters (listed as
    /// cards that cannot play, and R3D for resolution pairing).
    public var isMediaLibraryObject: Bool {
        isMovie || isRawVideoMaster || isStillImage
    }
}

/// Errors that can occur while parsing PTP ObjectInfo.
public enum PTPObjectInfoError: LocalizedError, Equatable, Sendable {
    /// The ObjectInfo dataset was shorter than the layout requires.
    case truncatedDataset

    public var errorDescription: String? {
        switch self {
        case .truncatedDataset:
            "Camera ObjectInfo dataset was shorter than expected."
        }
    }
}

/// Cursor reader for the ObjectInfo dataset — mirrors the `PTPDeviceInfoReader` idiom (little-endian
/// scalars + PTP UTF-16LE strings) with bounds checks that throw `PTPObjectInfoError.truncatedDataset`.
private struct PTPObjectInfoReader {
    init(data: Data) { self.bytes = Array(data) }

    private let bytes: [UInt8]
    private var offset = 0

    mutating func skip(byteCount: Int) throws {
        guard offset + byteCount <= bytes.count else { throw PTPObjectInfoError.truncatedDataset }
        offset += byteCount
    }

    mutating func readUInt16() throws -> UInt16 {
        guard offset + 2 <= bytes.count else { throw PTPObjectInfoError.truncatedDataset }
        defer { offset += 2 }
        return ByteCoding.readUInt16LE(bytes, at: offset)
    }

    mutating func readUInt32() throws -> UInt32 {
        guard offset + 4 <= bytes.count else { throw PTPObjectInfoError.truncatedDataset }
        defer { offset += 4 }
        return ByteCoding.readUInt32LE(bytes, at: offset)
    }

    /// Reads a PTP string: a UINT8 code-unit count (including the trailing NUL) then that many
    /// UTF-16LE units. Returns "" for a zero count and drops the trailing NUL.
    mutating func readString() throws -> String {
        guard offset < bytes.count else { throw PTPObjectInfoError.truncatedDataset }
        let characterCount = Int(bytes[offset])
        offset += 1
        guard characterCount > 0 else { return "" }
        guard offset + characterCount * 2 <= bytes.count else {
            throw PTPObjectInfoError.truncatedDataset
        }
        var codeUnits: [UInt16] = []
        codeUnits.reserveCapacity(characterCount)
        for _ in 0..<characterCount {
            codeUnits.append(ByteCoding.readUInt16LE(bytes, at: offset))
            offset += 2
        }
        if codeUnits.last == 0 { codeUnits.removeLast() }
        return String(decoding: codeUnits, as: UTF16.self)
    }
}
