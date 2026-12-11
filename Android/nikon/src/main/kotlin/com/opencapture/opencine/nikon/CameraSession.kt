package com.opencapture.opencine.nikon

import com.opencapture.opencine.core.CameraTimecode
import com.opencapture.opencine.media.FeedIncidentConnectFailure
import com.opencapture.opencine.vocabulary.ControlRefusal
import com.opencapture.opencine.vocabulary.RecordBlock
import com.opencapture.opencine.vocabulary.RecordInterruption
import com.opencapture.opencine.vocabulary.StorageReadout
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlin.time.Duration

private val noCameraSessionEvents: SharedFlow<CameraSessionEvent> =
    MutableSharedFlow<CameraSessionEvent>()

private val noReportedRecording: StateFlow<Boolean?> = MutableStateFlow<Boolean?>(null)

private val noLiveTimecode: StateFlow<CameraTimecode?> = MutableStateFlow<CameraTimecode?>(null)
private val noLiveRemainingRecordTime: StateFlow<Duration?> = MutableStateFlow<Duration?>(null)

private val noCameraProperties: StateFlow<CameraPropertySnapshot> =
    MutableStateFlow(CameraPropertySnapshot())

private val noCameraPropertyRefreshStatus: StateFlow<CameraPropertyRefreshStatus> =
    MutableStateFlow(CameraPropertyRefreshStatus.Idle)

private val alwaysReadyInitialMonitorProperties: StateFlow<Boolean> = MutableStateFlow(true)

private val noCameraRoundTripMilliseconds: StateFlow<Double?> = MutableStateFlow(null)

private val noCameraConnectionProgress: StateFlow<CameraConnectionProgress> =
    MutableStateFlow(CameraConnectionProgress())

/**
 * The operator-visible stage of a camera connection attempt.
 *
 * This deliberately distinguishes PTP-IP reachability from Nikon profile
 * pairing. A successful Init handshake only reaches [HANDSHAKING]; a camera
 * is not paired until its pairing request has been accepted and the profile
 * has survived the camera-side confirmation/reconnect cycle.
 */
public enum class CameraConnectionPhase {
    /** No connection work is active. */
    IDLE,

    /** The operator can now join the camera network. */
    READY_TO_JOIN,

    /** Android is joining the camera's Wi-Fi network. */
    JOINING_WIFI,

    /** The app is looking for a reachable camera endpoint. */
    DISCOVERING,

    /** PTP-IP transport/session establishment is in progress. */
    HANDSHAKING,

    /** Nikon first-time pairing is in progress. */
    PAIRING,

    /** The Nikon accepted pairing; confirm on the camera body and await its restart. */
    CONFIRM_ON_CAMERA,

    /** A validated profile is opening the live-view surface. */
    PREPARING_LIVE_VIEW,

    /** The camera profile is validated and ready for control. */
    CONNECTED,

    /** The current connection attempt failed. */
    FAILED,
}

/**
 * A connection phase and optional operator-facing detail from a camera session.
 *
 * The detail carries only display-safe information, such as a camera name or
 * pairing PIN. It must never contain Wi-Fi credentials or raw protocol data.
 * A [CameraConnectionPhase.FAILED] progress from the Swift session layer also
 * carries its typed [failure]; the app reads that, never the detail's words.
 */
public data class CameraConnectionProgress(
    public val phase: CameraConnectionPhase = CameraConnectionPhase.IDLE,
    public val detail: String = "",
    public val failure: CameraConnectionFailure? = null,
)

/**
 * Why a connect attempt failed, typed by the Swift session layer (`AndroidConnectFailure`, whose
 * raw values are [wireCode]). The app picks its copy and its recovery from this, never from the
 * failure message, as iOS does from `NativeCameraSessionError`.
 */
public enum class CameraConnectionFailure(internal val wireCode: Int) {
    /** Anything else; the message is the copy. */
    OTHER(0),

    /** The body refused this initiator: it no longer knows this phone. */
    REJECTED_INITIATOR(1),

    /** Another initiator holds the body. */
    BUSY(2),

    /** The body hung up mid-establishment. */
    CONNECTION_CLOSED(3),

    /** The body did not answer in time. */
    TIMEOUT(4),

    /** The body offered no pairing code. */
    PAIRING_CHALLENGE_UNAVAILABLE(5),

    /** The saved camera-side profile does not admit this initiator. */
    SAVED_PROFILE_REQUIRED(6),

    /** The dial target was not a numeric IPv4 address. */
    NON_NUMERIC_HOST(7),

    /** The network or the PTP-IP exchange failed below the camera's own answers. */
    UNREACHABLE(8),

    /**
     * The wake asked the network and the body never answered: asleep or not on this network. The
     * copy is [NikonBodyWake.silentMessage] with the app's camera name, as on iOS.
     */
    CAMERA_SILENT(9),

    /**
     * OpenSession was refused because the body is recording (Nikon MTP spec (ZR), section 6.2):
     * the take is safe and the recovery waits for it to end instead of failing (#429).
     */
    CAMERA_RECORDING(10),
    ;

    /**
     * The saved profile cannot open app control, so one fresh pairing is the remedy (iOS
     * `isSavedProfileUnavailable`): a refusal, a required first pairing, or a body that hangs up
     * during a pairing-skipped establishment.
     */
    public val savedProfileUnavailable: Boolean
        get() = this == REJECTED_INITIATOR || this == SAVED_PROFILE_REQUIRED || this == CONNECTION_CLOSED

    /**
     * The incident class of this failure for an opt-in automatic report
     * (`FeedIncidentRuntime.recordConnectFailure`). Swift twin:
     * `FeedIncidentConnectFailure(nikonConnectError:)`.
     */
    public val incidentFailure: FeedIncidentConnectFailure
        get() =
            when (this) {
                // A body still recording holds the recovery instead of failing it (#429); iOS's
                // `.cameraRecording` reads as other too.
                OTHER, NON_NUMERIC_HOST, CAMERA_RECORDING -> FeedIncidentConnectFailure.OTHER
                REJECTED_INITIATOR -> FeedIncidentConnectFailure.REJECTED_INITIATOR
                BUSY -> FeedIncidentConnectFailure.BUSY
                CONNECTION_CLOSED -> FeedIncidentConnectFailure.CONNECTION_CLOSED
                TIMEOUT -> FeedIncidentConnectFailure.TIMEOUT
                PAIRING_CHALLENGE_UNAVAILABLE -> FeedIncidentConnectFailure.PAIRING_UNAVAILABLE
                SAVED_PROFILE_REQUIRED -> FeedIncidentConnectFailure.SAVED_PROFILE_REQUIRED
                UNREACHABLE -> FeedIncidentConnectFailure.UNREACHABLE
                CAMERA_SILENT -> FeedIncidentConnectFailure.CAMERA_SILENT
            }

    public companion object {
        /** The failure for a wire code; an unknown code (a newer core) reads as [OTHER]. */
        public fun fromWire(code: Int): CameraConnectionFailure = entries.firstOrNull { it.wireCode == code } ?: OTHER
    }
}

/**
 * Connection lifecycle of a [CameraSession].
 *
 * Failure detail states (why a connect attempt ended back at
 * [Disconnected]) land together with the real core backend.
 */
public sealed interface CameraSessionState {
    /** No camera is connected and no attempt is in flight. */
    public data object Disconnected : CameraSessionState

    /** A connection attempt is in progress. */
    public data object Connecting : CameraSessionState

    /** A camera is connected and ready for control. */
    public data class Connected(val identity: CameraIdentity) : CameraSessionState
}

/**
 * The camera's movie-record lifecycle as exposed to the Android shell.
 *
 * `STARTING` and `STOPPING` keep an accepted command visible while the camera
 * applies it; callers must not send a second command until the state returns
 * to a stable value.
 */
public enum class CameraRecordingState {
    /** The connected camera is not recording. */
    STANDBY,

    /** A start command is in flight. */
    STARTING,

    /** The camera is recording to its card. */
    RECORDING,

    /** A stop command is in flight. */
    STOPPING,
}

/**
 * A human-readable movie-control selection that the Android shell may ask a
 * connected camera to apply.
 *
 * The selection label is supplied separately to
 * [CameraSession.applyControl]. Kotlin never encodes PTP property identifiers
 * or raw values: the shared Swift core validates the label and builds the
 * Nikon write sequence.
 */
public enum class CameraControl {
    /** Movie ISO sensitivity, such as `"800"`. */
    ISO,

    /**
     * Movie ISO auto/manual (`MovISOAutoControl`), `"ON"` or `"OFF"`.
     * Independent of [EXPOSURE_MODE] Auto.
     */
    ISO_AUTO,

    /** Movie shutter speed or angle, such as `"1/50"` or `"180.0°"`. */
    SHUTTER,

    /** Lens aperture, such as `"f/2.8"`. */
    IRIS,

    /** White-balance preset or Kelvin selection, such as `"5600K"`. */
    WHITE_BALANCE,

    /** Movie autofocus mode, such as `"AF-C"`. */
    FOCUS_MODE,

    /** Movie autofocus area, such as `"Subject"`. */
    FOCUS_AREA,

    /** Movie autofocus subject-detection mode, such as `"People"`. */
    FOCUS_SUBJECT,

    /** Exposure-program selection, such as `"M"`. */
    EXPOSURE_MODE,

    /** Audio input sensitivity, such as `"Auto"` or `"12"`. */
    AUDIO_SENSITIVITY,

    /** Audio input source, such as `"Mic"` or `"Line"`. */
    AUDIO_INPUT,

    /** Wind-noise filter selection, `"ON"` or `"OFF"`. */
    WIND_FILTER,

    /** Input attenuator selection, `"ON"` or `"OFF"`. */
    ATTENUATOR,

    /** 32-bit float audio recording selection, `"ON"` or `"OFF"`. */
    AUDIO_32_BIT_FLOAT,

    /** Camera-advertised dual-base ISO circuit, `"Low"` or `"High"`. */
    BASE_ISO,

    /** Camera-advertised shutter display circuit, `"Angle"` or `"Speed"`. */
    SHUTTER_MODE,

    /** Camera-advertised movie shutter lock state. */
    SHUTTER_LOCK,

    /** Fine-tune selection for the active camera white-balance mode. */
    WHITE_BALANCE_TINT,

    /** Exact camera-advertised recording resolution and frame-rate mode. */
    RESOLUTION_FRAMERATE,

    /** Exact camera-advertised recording codec mode. */
    CODEC,

    /** Camera-advertised movie vibration-reduction mode. */
    VIBRATION_REDUCTION,

    /** Camera-advertised electronic vibration-reduction state. */
    ELECTRONIC_VR,

    /** Video menu Hi-Res Zoom ([NikonHiResZoom]): `"Off"` or `"On"`. */
    HI_RES_ZOOM,

    // Stills / photo-mode controls (photography pickers; the movie controls
    // above stay untouched in photo mode).

    /** Stills ISO sensitivity, such as `"800"`. */
    STILL_ISO,

    /** Stills Auto-ISO toggle, `"On"` or `"Off"`. */
    STILL_ISO_AUTO,

    /** Stills shutter speed, such as `"1/250"`, `"30s"`, or `"Bulb"`. */
    STILL_SHUTTER,

    /** Stills lens aperture, such as `"f/2.8"`. */
    STILL_IRIS,

    /** Still release/drive mode, such as `"Single"` or `"Continuous H"`. */
    STILL_DRIVE,

    /** Stills autofocus mode, such as `"AF-S"`. */
    STILL_FOCUS_MODE,

    /** Stills autofocus area, such as `"Wide-L"`. */
    STILL_FOCUS_AREA,

    /** Stills subject-detection mode, such as `"People"`. */
    STILL_FOCUS_SUBJECT,

    /** Exposure metering pattern, such as `"Matrix"`. */
    STILL_METER,

    /** Photo sensor crop, such as `"FX"` or `"16:9"`. */
    STILL_IMAGE_AREA,

    /** Camera-enumerated still image-size string, sent back verbatim. */
    STILL_IMAGE_SIZE,

    /** Still image quality, such as `"RAW+JPEG Fine"`. */
    STILL_QUALITY,

    /** NEF (RAW) recording compression, such as `"High efficiency★"`. */
    STILL_RAW_COMPRESSION,

    /** The shooting program a U bank runs as (`"P"`/`"S"`/`"A"`/`"M"`). */
    STILL_USER_MODE_PROGRAM,

    /** Active picture control (profile), such as `"Standard"` or `"Cloud 3"`. */
    STILL_PICTURE_CONTROL,

    /** Movie tone (colour) of the active codec, such as `"N-Log"`; Swift picks the property. */
    MOVIE_TONE,

    /** Movie AF speed, `"-5"` (slow) to `"+5"` (fast) ([NikonMovieAutofocus]). */
    MOVIE_AF_SPEED,

    /** When the movie AF speed applies: `"Always"` or `"REC only"`. */
    MOVIE_AF_SPEED_APPLY,

    /** Movie AF tracking sensitivity, `"1"` (high) to `"7"` (low). */
    MOVIE_AF_TRACKING_SENSITIVITY,

    /** The camera magnifier ([NikonFocusPunch]): `"Off"` or a magnification such as `"200%"`. */
    FOCUS_PUNCH,

    /** Video exposure compensation, such as `"+0.7"` (`MovieExposureBiasCompensation` 0xD1AB). */
    EXPOSURE_COMPENSATION,

    /** Photo exposure compensation, such as `"−1.3"` (`ExposureBiasCompensation` 0x5010). */
    STILL_EXPOSURE_COMPENSATION,

    /** Recording timecode: `"Off"`, `"On"` or `"On + HDMI"` ([NikonTimecodeSettings]). */
    RECORD_TIMECODE,

    /** Timecode count-up method: `"Rec Run"` or `"Free Run"`. */
    TIMECODE_COUNT_UP,

    /** Timecode drop frame: `"Off"` or `"On"`. */
    TIMECODE_DROP_FRAME,

    /**
     * Timecode origin: `"00:00:00:00"` (or `"Reset"`) resets the count, `"Current time"` follows
     * the camera clock, any other `HH:MM:SS:FF` sets a manual start.
     */
    TIMECODE_ORIGIN,

    /** The video card slot (`MovieRecordDestination`), `"Slot 1"` or `"Slot 2"`. */
    MOVIE_RECORD_SLOT,
}

/** Progress of a still release as reported by polling after the release op. */
public enum class StillReleasePoll {
    /** The release (including every frame of a burst) finished. */
    COMPLETE,

    /** AF / shooting / self-timer still running; poll again. */
    IN_PROGRESS,

    /** A bulb or time exposure is holding the shutter open. */
    OPEN_SHUTTER,

    /** The release failed (out of focus, storage full, …) or could not be polled. */
    FAILED,
}

/**
 * One relative manual-focus drive outcome. There is no absolute position
 * readout; the control is relative, like a follow-focus ring.
 */
public sealed interface MFDriveOutcome {
    /** The lens finished moving the requested amount. */
    public data object Complete : MFDriveOutcome

    /** The drive hit the travel end (near or infinity limit). */
    public data object EndOfTravel : MFDriveOutcome

    /** The requested amount was below what the lens can move. */
    public data object StepTooSmall : MFDriveOutcome

    /**
     * The body refused the drive; a busy channel retries silently; a lens
     * the body cannot drive (mechanical ring) surfaces once with this code.
     */
    public data class Refused(val rawResponseCode: Int) : MFDriveOutcome
}

/** The camera's active movie-shutter display convention. */
public enum class CameraShutterMode {
    /** The camera displays a reciprocal exposure time, such as `1/50`. */
    SPEED,

    /** The camera displays a shutter angle, such as `180°`. */
    ANGLE,
}

/** Camera-derived temperature/warning state, never a fabricated temperature reading. */
public enum class CameraTemperatureStatus {
    /** The camera reported a clear warning aggregate. */
    NORMAL,

    /** The camera reported a warning whose specific bit is not yet hardware-verified. */
    WARNING,

    /** The camera reported its hardware-verified overheating state. */
    HOT,
}

/** Capacity and free space for the connected camera's active recording card. */
public data class CameraStorageStatus(
    /** Total capacity in bytes, or zero only when the camera explicitly reports it as unknown. */
    val totalCapacityBytes: Long,
    /** Currently free capacity in bytes. */
    val freeSpaceBytes: Long,
) {
    /** The shared storage readout (A5-11); null for a negative free space or one above a known capacity. */
    val readout: StorageReadout?
        get() = if (freeSpaceBytes < 0 || (totalCapacityBytes > 0 && freeSpaceBytes > totalCapacityBytes)) null
        else StorageReadout(freeSpaceBytes, totalCapacityBytes)
}

/** Capacity and identity for one connected camera recording card. */
public data class CameraStorageSlotStatus(
    /** Authoritative unsigned PTP StorageID represented exactly in a Kotlin [Long]. */
    val storageId: Long,
    /** One-based camera order after unusable storage IDs are removed. */
    val slotNumber: Int,
    /** Total capacity in bytes, or zero only when the camera explicitly reports it as unknown. */
    val totalCapacityBytes: Long,
    /** Currently free capacity in bytes. */
    val freeSpaceBytes: Long,
)

/**
 * One bit depth a codec picker row can be recorded at, as grouped by the Swift core.
 *
 * [writeValue] is the label the codec write resolves to a single advertised value, so choosing a
 * depth never means reading one out of a label or carrying a protocol raw across JNI.
 */
public data class CodecBitDepthOption(
    /** The codec row this depth belongs to ("H.265"). */
    val codec: String,
    /** Button caption ("10-bit"). */
    val label: String,
    /** Exact advertised label to write for this depth ("H.265 10-bit"). */
    val writeValue: String,
)

/**
 * Swift-authorized control labels whose protocol values remain in the native session.
 *
 * Values normally come from the connected body's descriptors. A Nikon ZR may also receive a
 * model-scoped fallback for stable controls that its firmware omits or temporarily narrows. An
 * empty list means no safe write domain is known in the current mode. Kotlin must never synthesize
 * values for these fields.
 */
public data class CameraControlCapabilities(
    /** Movie ISO values valid for the active codec and base-ISO circuit. */
    val isoValues: List<String> = emptyList(),
    /** Photo ISO values the body lists (ExposureIndexEx), low to high; empty until read. */
    val stillIsoValues: List<String> = emptyList(),
    /** Values from the active shutter angle/speed descriptor. */
    val shutterValues: List<String> = emptyList(),
    /** Apertures advertised for the mounted lens, or the body-scoped lens fallback. */
    val irisValues: List<String> = emptyList(),
    /** Kelvin and preset white-balance values valid on the connected body. */
    val whiteBalanceValues: List<String> = emptyList(),
    /** Movie autofocus modes valid on the connected body. */
    val focusModes: List<String> = emptyList(),
    /** Movie autofocus areas valid on the connected body. */
    val focusAreas: List<String> = emptyList(),
    /** Movie autofocus subject modes valid on the connected body. */
    val focusSubjects: List<String> = emptyList(),
    /** Audio-input sensitivity values valid on the connected body. */
    val audioSensitivities: List<String> = emptyList(),
    /** Audio input-source values valid on the connected body. */
    val audioInputs: List<String> = emptyList(),
    /** Wind-filter values valid on the connected body. */
    val windFilters: List<String> = emptyList(),
    /** Input-attenuator values valid on the connected body. */
    val attenuators: List<String> = emptyList(),
    /** 32-bit-float audio states valid on the connected body. */
    val audio32BitFloat: List<String> = emptyList(),
    /** Video card slots the body offers (`"Slot 1"`, `"Slot 2"`); empty without the property. */
    val movieRecordSlots: List<String> = emptyList(),
    /** Dual-base ISO circuits advertised by the camera. */
    val baseIso: List<String> = emptyList(),
    /** Shutter display circuits advertised by the camera. */
    val shutterModes: List<String> = emptyList(),
    /** Shutter lock states advertised by the camera. */
    val shutterLocks: List<String> = emptyList(),
    /** Fine-tune grid values for the active advertised WB tune property. */
    val whiteBalanceTints: List<String> = emptyList(),
    /** Exact recording resolution/frame-rate modes advertised by the camera. */
    val resolutionFrameRates: List<String> = emptyList(),
    /** Exact codec modes advertised by the camera. */
    val codecs: List<String> = emptyList(),
    /** Movie VR modes advertised by the camera. */
    val vibrationReduction: List<String> = emptyList(),
    /** Electronic-VR states advertised by the camera. */
    val electronicVr: List<String> = emptyList(),
    /** Hi-Res Zoom labels (`"Off"`, `"On"`) when the body describes the property, else empty. */
    val hiResZoom: List<String> = emptyList(),
    /** Photo image-size strings enumerated by the camera, verbatim. */
    val imageSizes: List<String> = emptyList(),
    /**
     * Exposure programs the body advertises, in the body's order. Empty means the body did not
     * enumerate them; the shell then keeps a conservative ladder and never synthesises the U
     * banks a body may not have.
     */
    val exposureModes: List<String> = emptyList(),
    /** Inner programs a U bank can run as, when the body advertises the property. */
    val userModePrograms: List<String> = emptyList(),
    /** Release/drive modes the body advertises, in its own release-mode order. */
    val driveModes: List<String> = emptyList(),
    /** Metering patterns the body advertises. */
    val meteringModes: List<String> = emptyList(),
    /** Picture controls the body advertises, including only the slots it actually has. */
    val pictureControls: List<String> = emptyList(),
    /**
     * NEF (RAW) recording compressions the body advertises. First-generation Z bodies use the
     * Compressed/Uncompressed pair and reject the modern trio, so this must come from the body.
     */
    val rawCompressions: List<String> = emptyList(),
    /** Video EV labels low to high: the body's list, or its step ladder when it lists none. */
    val exposureCompensations: List<String> = emptyList(),
    /** Photo EV labels low to high, the same way. */
    val stillExposureCompensations: List<String> = emptyList(),
    /**
     * The camera magnifier's ladder from the body's own descriptor (`"Off"`, `"50%"` ...), decided
     * by the shared Swift core ([NikonFocusPunch]). Empty when the body describes none.
     */
    val focusPunchSteps: List<String> = emptyList(),
    /**
     * Bit depths behind the [codecs] rows. Present only for codecs the body advertises at more
     * than one depth; the Swift core makes that call ([PTPCameraCodecFamily]), so a depth button
     * can never name a combination this body did not offer.
     */
    val codecBitDepths: List<CodecBitDepthOption> = emptyList(),
    /**
     * The movie tones (colour) the body offers for the active codec, or the codec's fixed tone
     * (R3D NE: Log3G10), decided by the shared Swift core. Empty when the codec has none.
     */
    val movieTones: List<String> = emptyList(),
    /** Whether the operator can change the tone (more than one offered, not codec-fixed). */
    val movieToneEditable: Boolean = false,
    /** Actual f-number descriptor choices, excluding the legacy body/lens fallback. */
    val advertisedIrisValues: List<String> = emptyList(),
    /** Native mode axes from Swift, with the exact advertised write token. */
    val recordingFormats: List<NikonRecordingFormatPresentation> = emptyList(),
    /** Actual movie-VR descriptor evidence, separate from the effective option list. */
    val vibrationReductionDescriptor: NikonDescriptorEvidence = NikonDescriptorEvidence(),
    /** Actual electronic-VR descriptor evidence, separate from the effective option list. */
    val electronicVrDescriptor: NikonDescriptorEvidence = NikonDescriptorEvidence(),
) {
    /** Returns the advertised labels for one descriptor-dependent control. */
    public fun options(control: CameraControl): List<String> =
        when (control) {
            CameraControl.ISO -> isoValues
            CameraControl.ISO_AUTO -> listOf("ON", "OFF")
            CameraControl.SHUTTER -> shutterValues
            CameraControl.IRIS -> irisValues
            CameraControl.WHITE_BALANCE -> whiteBalanceValues
            // Photo mode: the facade swaps shutter/WB/iris domains to the
            // stills enums, so the still controls read the same lists.
            CameraControl.STILL_SHUTTER -> shutterValues
            CameraControl.STILL_IRIS -> irisValues
            CameraControl.STILL_IMAGE_SIZE -> imageSizes
            CameraControl.FOCUS_MODE -> focusModes
            CameraControl.FOCUS_AREA -> focusAreas
            CameraControl.FOCUS_SUBJECT -> focusSubjects
            // Photo mode: the facade describes the STILLS focus properties into the same three
            // lists, so the stills tabs read them like the movie ones do.
            CameraControl.STILL_FOCUS_MODE -> focusModes
            CameraControl.STILL_FOCUS_AREA -> focusAreas
            CameraControl.STILL_FOCUS_SUBJECT -> focusSubjects
            // The body's own function-picker domains (#274).
            CameraControl.EXPOSURE_MODE -> exposureModes
            CameraControl.STILL_USER_MODE_PROGRAM -> userModePrograms
            CameraControl.STILL_DRIVE -> driveModes
            CameraControl.STILL_METER -> meteringModes
            CameraControl.STILL_PICTURE_CONTROL -> pictureControls
            CameraControl.STILL_RAW_COMPRESSION -> rawCompressions
            CameraControl.AUDIO_SENSITIVITY -> audioSensitivities
            CameraControl.AUDIO_INPUT -> audioInputs
            CameraControl.WIND_FILTER -> windFilters
            CameraControl.ATTENUATOR -> attenuators
            CameraControl.AUDIO_32_BIT_FLOAT -> audio32BitFloat
            CameraControl.BASE_ISO -> baseIso
            CameraControl.SHUTTER_MODE -> shutterModes
            CameraControl.SHUTTER_LOCK -> shutterLocks
            CameraControl.WHITE_BALANCE_TINT -> whiteBalanceTints
            CameraControl.RESOLUTION_FRAMERATE -> resolutionFrameRates
            CameraControl.CODEC -> codecs
            CameraControl.VIBRATION_REDUCTION -> vibrationReduction
            CameraControl.ELECTRONIC_VR -> electronicVr
            CameraControl.HI_RES_ZOOM -> hiResZoom
            CameraControl.MOVIE_TONE -> if (movieToneEditable) movieTones else emptyList()
            // Fixed ladders on every Z body; the body is the authority.
            CameraControl.MOVIE_AF_SPEED -> NikonMovieAutofocus.speedOptions
            CameraControl.MOVIE_AF_SPEED_APPLY -> NikonMovieAutofocus.applyOptions
            CameraControl.MOVIE_AF_TRACKING_SENSITIVITY -> NikonMovieAutofocus.trackingSensitivityOptions
            CameraControl.FOCUS_PUNCH -> focusPunchSteps
            CameraControl.EXPOSURE_COMPENSATION -> exposureCompensations
            CameraControl.STILL_EXPOSURE_COMPENSATION -> stillExposureCompensations
            CameraControl.STILL_ISO -> stillIsoValues
            // Fixed spec choices on every body that has them; the body is the authority.
            CameraControl.RECORD_TIMECODE -> NikonTimecodeSettings.recordingOptions
            CameraControl.TIMECODE_COUNT_UP -> NikonTimecodeSettings.countUpOptions
            CameraControl.TIMECODE_DROP_FRAME -> NikonTimecodeSettings.dropFrameOptions
            CameraControl.TIMECODE_ORIGIN -> NikonTimecodeSettings.originPresets
            CameraControl.MOVIE_RECORD_SLOT -> movieRecordSlots
            else -> emptyList()
        }
}

/**
 * Real, progressively populated camera-property readback for the Android shell.
 *
 * Every value originates in the shared Swift core's `PTPCameraPropertySnapshot`.
 * A `null` field means the body has not reported that property or does not support
 * it in its current mode; it never means a UI/demo fallback value.
 */
public data class CameraPropertySnapshot(
    /** Movie ISO sensitivity. */
    val iso: Long? = null,
    /** Dual-base ISO circuit label when the camera exposes one. */
    val baseIso: String? = null,
    /**
     * Movie ISO auto (`MovISOAutoControl` 0xD0AD). `true` = camera owns ISO.
     * Independent of [exposureMode] Auto.
     */
    val isoAuto: Boolean? = null,
    /** Exposure-program label, such as `M`. */
    val exposureMode: String? = null,
    /** The camera's active shutter display convention. */
    val shutterMode: CameraShutterMode? = null,
    /** Whether the camera reports its movie shutter control as locked. */
    val shutterLocked: Boolean? = null,
    /** Reciprocal shutter-speed label, such as `1/50`. */
    val shutterSpeed: String? = null,
    /** Shutter-angle label, such as `180°`. */
    val shutterAngle: String? = null,
    /** Current aperture label. */
    val iris: String? = null,
    /** MOVIE white-balance mode label (`MovWhiteBalance`). */
    val whiteBalanceMode: String? = null,
    /**
     * STILLS white-balance mode label (`WhiteBalance`, 0x5005); a different camera setting that
     * happens to decode through the same table. See [activeWhiteBalanceMode].
     */
    val stillWhiteBalanceMode: String? = null,
    /** White-balance colour temperature in Kelvin when the body reports one. */
    val whiteBalanceKelvin: Int? = null,
    /** Recording resolution label. */
    val resolution: String? = null,
    /** Recording frame rate. */
    val frameRate: Int? = null,
    /** Camera-reported recording codec label. */
    val codec: String? = null,
    /** Positively identified recording log label; containers with selectable tone stay unknown. */
    val tone: String? = null,
    /** Shared-core resolution/frame-rate label matching the active advertised option. */
    val resolutionFrameRate: String? = null,
    /** Shared-core short codec label matching the active advertised option. */
    val codecSelection: String? = null,
    /** Caption of the depth the body is recording at, when [codecSelection]'s row offers a choice. */
    val codecBitDepth: String? = null,
    /** The active codec's reported movie tone (`SDR`, `HLG`, `N-Log`, `Log3G10`); null while unknown. */
    val movieTone: String? = null,
    /** Active camera white-balance fine-tune label. */
    val whiteBalanceTint: String? = null,
    /** Battery percentage. */
    val batteryPercent: Int? = null,
    /** Whether the body reports external or USB power. */
    val externalPower: Boolean? = null,
    /** Raw camera warning aggregate, retained without speculative bit decoding. */
    val warningRaw: Int? = null,
    /** Semantic temperature/warning state derived only after [warningRaw] is read. */
    val temperatureStatus: CameraTemperatureStatus? = null,
    /** Current recording-card capacity/free-space readback. */
    val storage: CameraStorageStatus? = null,
    /** Every valid recording card in camera-advertised order. */
    val storageSlots: List<CameraStorageSlotStatus> = emptyList(),
    /** Derived mounted-lens description when sufficient lens properties are available. */
    val lens: String? = null,
    /** Current focal-length label. */
    val focalLength: String? = null,
    /** Movie focus-mode label. */
    val focusMode: String? = null,
    /**
     * STILLS focus-mode label (`FocusMode` 0x500A / `StillFocusMode` 0xD061); a different camera
     * setting that decodes into the same label family. See [activeFocusMode].
     */
    val stillFocusMode: String? = null,
    /** Movie focus-area label. */
    val focusArea: String? = null,
    /** Movie focus subject-detection label. */
    val focusSubject: String? = null,
    /** Movie AF speed (`"-5"` to `"+5"`); null until read or on a body without it. */
    val movieAfSpeed: String? = null,
    /** When the movie AF speed applies (`"Always"`, `"REC only"`); null while unknown. */
    val movieAfSpeedApply: String? = null,
    /** Movie AF tracking sensitivity (`"1"` to `"7"`); null while unknown. */
    val movieAfTrackingSensitivity: String? = null,
    /** The camera magnifier: `"Off"`, a magnification such as `"200%"`, or `"On"`; null until read. */
    val focusPunch: String? = null,
    /** Recording timecode (`"Off"`, `"On"`, `"On + HDMI"`); null until read or on a body without it. */
    val recordTimecode: String? = null,
    /** Timecode count-up method (`"Rec Run"`, `"Free Run"`); null while unknown. */
    val timecodeCountUp: String? = null,
    /** Timecode drop frame (`"Off"`, `"On"`); null while unknown. */
    val timecodeDropFrame: String? = null,
    /** Timecode origin (`"00:00:00:00"`, `HH:MM:SS:FF`, `"Current time"`); null while unknown. */
    val timecodeOrigin: String? = null,
    /** Microphone sensitivity label. */
    val microphoneSensitivity: String? = null,
    /** Microphone level label. */
    val microphoneLevel: String? = null,
    /** Wind-noise-reduction label. */
    val windFilter: String? = null,
    /** Input-attenuator label. */
    val inputAttenuator: String? = null,
    /** Audio input source label. */
    val audioInput: String? = null,
    /** Audio input sensitivity label. */
    val audioSensitivity: String? = null,
    /** 32-bit-float audio-recording label. */
    val audio32BitFloat: String? = null,
    /** The slot the body records video to, `"Slot 1"` or `"Slot 2"` (`MovieRecordDestination`). */
    val movieRecordSlot: String? = null,
    /** Movie vibration-reduction label. */
    val vibrationReduction: String? = null,
    /** Electronic vibration-reduction label. */
    val electronicVr: String? = null,
    /** Whether the mounted lens is a power zoom lens ([NikonPowerZoom]); null until read. */
    val powerZoomLens: Boolean? = null,
    /** Video menu Hi-Res Zoom: `"Off"` or `"On"`; null on bodies without it. */
    val hiResZoom: String? = null,
    /** Camera framing-grid label. */
    val cameraGrid: String? = null,
    /**
     * Photo vs video live-view mode (`LiveViewSelector`). `"photo"` or `"video"`.
     * When `"photo"`, the shell presents photography chrome instead of the cinema strip.
     */
    val captureSelector: String? = null,
    /** Still release/drive mode label (`StillCaptureMode`), such as `Single` or `C30`. */
    val stillCaptureMode: String? = null,
    /** Stills tone mode label (`SDR` or `HLG`); the photo live-view preview rendering. */
    val stillToneMode: String? = null,
    /** Still image size label. */
    val imageSize: String? = null,
    /** Still compression / quality label. */
    val compression: String? = null,
    /** Exposure metering label. */
    val meteringMode: String? = null,
    /** Flash mode label. */
    val flashMode: String? = null,
    /** Photo exposure-compensation label (`ExposureBiasCompensation` 0x5010). */
    val exposureBias: String? = null,
    /** Video exposure-compensation label (`MovieExposureBiasCompensation` 0xD1AB). */
    val movieExposureBias: String? = null,
    /** Frames remaining on the active card in photo mode. */
    val shotsRemaining: Int? = null,
    /** Photo sensor-crop (image area) label, such as `FX` or `16:9`. */
    val imageArea: String? = null,
    /** NEF (RAW) recording compression label. */
    val rawCompression: String? = null,
    /** The shooting program the active U bank runs as (`P`/`S`/`A`/`M`). */
    val userModeProgram: String? = null,
    /** Active picture-control (profile) label, such as `Standard`. */
    val pictureControl: String? = null,
    /**
     * The video menu's Picture Control (`MovieActivePicCtrlItem`), such as `Flat` or
     * `Same as photo`. Custom slots read by their stored names, as [pictureControl] does.
     */
    val moviePictureControl: String? = null,
    /** The body's exposure-indicator needle in 1/6 EV steps (±60 == ±10 EV). */
    val evIndicatorSixths: Int? = null,
    /** Whether the body reports its exposure indicator lit (value undefined while off). */
    val evIndicatorLit: Boolean? = null,
    /**
     * Why the camera would refuse a record start now, most actionable first; empty when nothing
     * blocks it, null while the body has not reported (outside live view, or no such property).
     * Decoded in Swift; a poll can be stale, so this dims the record control but never blocks it.
     */
    val recordBlocks: List<RecordBlock>? = null,
    /**
     * True when the shared core wants a bounded auto-exposure re-read (P/A/S/Auto
     * or Auto ISO owns shutter, iris, and/or working ISO). Kotlin only uses this
     * as a cadence gate; it never picks the Nikon property.
     */
    val autoExposurePoll: Boolean = false,
    /** Current descriptor-dependent camera-control capabilities. */
    val controlCapabilities: CameraControlCapabilities = CameraControlCapabilities(),
) {
    /**
     * The snapshot a restart or recovery of the same body starts from: every reading cleared,
     * the last reported photo/video selector and shot count kept. A dropped link does not switch
     * the body to video, so the reconnecting and disconnected chrome keep the capture mode the
     * operator was in; the first readback of the new session replaces both. An operator
     * disconnect or another camera starts from an empty snapshot instead. Mirrors shared-core
     * `retainingCaptureMode()`.
     */
    public fun retainingCaptureMode(): CameraPropertySnapshot =
        CameraPropertySnapshot(captureSelector = captureSelector, shotsRemaining = shotsRemaining)

    /**
     * The white-balance mode belonging to the side of the camera currently on screen.
     *
     * Falls back to the other one only when its own has never been reported, so a body that has
     * only ever pushed one of the two still reads out; but a value from the wrong side never
     * overwrites a value from the right one. Mirrors shared-core `activeWBMode(photography:)`.
     */
    public fun activeWhiteBalanceMode(photography: Boolean): String? =
        if (photography) {
            stillWhiteBalanceMode ?: whiteBalanceMode
        } else {
            whiteBalanceMode ?: stillWhiteBalanceMode
        }

    /**
     * The focus mode belonging to the side of the camera currently on screen.
     *
     * Unlike [activeWhiteBalanceMode], this does not fall back to the other side. Movie AF-F is
     * not a stills mode; borrowing it is how the photo strip showed AF-F (or ", ") while the
     * Focus panel confirmed AF-S, and how a video tap fired a one-shot drive into AF-F (#272).
     * Mirrors shared-core `activeFocusMode(photography:)`.
     */
    public fun activeFocusMode(photography: Boolean): String? =
        if (photography) stillFocusMode else focusMode
}

/** The non-terminal reason an Android property refresh could not update the snapshot. */
public enum class CameraPropertyRefreshFailure {
    /** No camera control session is connected. */
    NOT_CONNECTED,

    /** The shared Swift protocol library is not bundled into this APK. */
    CORE_UNAVAILABLE,

    /** Camera media owns the command channel until the media screen closes. */
    MEDIA_BUSY,

    /** The requested property is unsupported or unavailable in the current camera mode. */
    UNSUPPORTED_PROPERTY,

    /** A transient command-channel failure prevented this readback. */
    TRANSPORT_FAILED,
}

/** Current readback activity for [CameraSession.cameraProperties]. */
public sealed interface CameraPropertyRefreshStatus {
    /** No connected-session refresh is currently scheduled. */
    public data object Idle : CameraPropertyRefreshStatus

    /** A bounded bootstrap, periodic, or event-triggered read is in flight. */
    public data object Refreshing : CameraPropertyRefreshStatus

    /** The latest read completed and [CameraSession.cameraProperties] is current as far as supported. */
    public data object Ready : CameraPropertyRefreshStatus

    /** The latest read was skipped or failed without changing camera connection state. */
    public data class Degraded(val failure: CameraPropertyRefreshFailure) :
        CameraPropertyRefreshStatus
}

/**
 * One camera-pushed PTP event observed on a connected session's event socket.
 *
 * PTP event codes and parameters are unsigned wire values. Kotlin represents
 * them as non-negative [Int] / [Long] values so unknown Nikon events are
 * preserved instead of being decoded speculatively. Every variant retains the
 * complete wire fields through [rawEventCode], [transactionId], and
 * [rawParameters].
 */
public sealed interface CameraSessionEvent {
    /** The exact PTP event code sent by the camera (`0..0xFFFF`). */
    public val rawEventCode: Int

    /** The exact PTP transaction ID associated with this event (`0..0xFFFFFFFF`). */
    public val transactionId: Long

    /** All raw UINT32 event parameters in their original order. */
    public val rawParameters: List<Long>

    /** Nikon MovieRecordStarted (`0xC10A`), an authoritative recording transition. */
    public data class RecordingStarted(
        override val rawEventCode: Int,
        override val transactionId: Long,
        override val rawParameters: List<Long>,
    ) : CameraSessionEvent

    /** Nikon MovieRecordComplete (`0xC108`), an authoritative standby transition. */
    public data class RecordingStopped(
        override val rawEventCode: Int,
        override val transactionId: Long,
        override val rawParameters: List<Long>,
    ) : CameraSessionEvent

    /**
     * Nikon MovieRecordInterrupted (`0xC105`). [errorCode] is the camera's raw parameter 1;
     * [interruption] names only what Nikon documents for it.
     */
    public data class RecordingInterrupted(
        override val rawEventCode: Int,
        override val transactionId: Long,
        override val rawParameters: List<Long>,
        val errorCode: Long?,
    ) : CameraSessionEvent {
        /**
         * 2 is a low-speed card error; 1 and any other value a camera error (Nikon MTP spec,
         * ZR). Swift twin: `RecordInterruption(nikonErrorCode:)`.
         */
        public val interruption: RecordInterruption
            get() = if (errorCode == 2L) RecordInterruption.CARD_TOO_SLOW else RecordInterruption.CAMERA_ERROR
    }

    /**
     * Standard capture-complete (`0x400D`): a still capture run finished
     * writing (one per run/destination). Fires for body-fired and remote
     * releases alike; the shell syncs instant playback and the shots
     * readout from it when no app release is in flight.
     */
    public data class StillCaptureCompleted(
        override val rawEventCode: Int,
        override val transactionId: Long,
        override val rawParameters: List<Long>,
    ) : CameraSessionEvent

    /**
     * Standard DevicePropChanged (`0x4006`). [propertyCode] is its first raw
     * UINT32 parameter when present; no property value is invented by this
     * notification alone.
     */
    public data class PropertyChanged(
        override val rawEventCode: Int,
        override val transactionId: Long,
        override val rawParameters: List<Long>,
        val propertyCode: Long?,
    ) : CameraSessionEvent

    /** A valid camera event whose model-specific semantics are not known here. */
    public data class Unknown(
        override val rawEventCode: Int,
        override val transactionId: Long,
        override val rawParameters: List<Long>,
    ) : CameraSessionEvent
}

/** Typed failures from [CameraSession.setRecording]. */
public sealed class CameraRecordingException(message: String) : Exception(message) {
    /** A recording command needs a connected camera session. */
    public data object NotConnected :
        CameraRecordingException("Connect to a camera before changing recording.")

    /** The Swift protocol library was not bundled into the installed APK. */
    public data object CoreUnavailable :
        CameraRecordingException("The shared camera core is unavailable in this app build.")

    /** Camera media owns the serialized command channel. */
    public data object MediaBusy :
        CameraRecordingException("Close camera media before changing recording.")

    /** The camera received and rejected the Nikon recording command. */
    public data object CommandRejected :
        CameraRecordingException("The camera rejected the recording command.")

    /**
     * The camera refused a record start and said why: [blocks] most actionable first, decoded in
     * Swift from MovieRecProhibitionCondition or the response code. The message is the red notice.
     */
    public data class Refused(val blocks: List<RecordBlock>) :
        CameraRecordingException((RecordBlock.primary(blocks) ?: RecordBlock.REFUSED).notice)

    /** This session implementation has no protocol path for recording control. */
    public data object Unsupported :
        CameraRecordingException("This camera connection cannot control recording.")

    /** The command channel failed before the camera confirmed the command. */
    public data object TransportFailed :
        CameraRecordingException("The camera connection failed while changing recording.")
}

/** Typed failures from [CameraSession.applyControl]. */
public sealed class CameraControlException(message: String) : Exception(message) {
    /** A camera-control write needs a connected camera session. */
    public data object NotConnected :
        CameraControlException("Connect to a camera before changing a camera control.")

    /** The Swift protocol library was not bundled into the installed APK. */
    public data object CoreUnavailable :
        CameraControlException("The shared camera core is unavailable in this app build.")

    /** Camera media owns the serialized command channel. */
    public data object MediaBusy :
        CameraControlException("Close camera media before changing a camera control.")

    /** The selection is not supported by the camera-control protocol surface. */
    public data object UnsupportedSelection :
        CameraControlException("This camera control or value is not supported.")

    /** The camera received and rejected the property write. */
    public data object CommandRejected :
        CameraControlException("The camera rejected the control change.")

    /** The camera accepted the write response but did not confirm the requested value. */
    public data object ReadbackMismatch :
        CameraControlException(ControlRefusal.NOT_APPLIED.detail)

    /**
     * The camera refused the write and said why, in the shared operator words of [refusal]
     * ([ControlRefusal.detail] is the message). A [ControlRefusal.SET_ON_CAMERA_DIAL] refusal is
     * the cue to offer [CameraSession.holdRemoteMode].
     */
    public data class Refused(public val refusal: ControlRefusal) :
        CameraControlException(refusal.detail)

    /** The command channel failed before the camera confirmed the write. */
    public data object TransportFailed :
        CameraControlException("The camera connection failed while changing a control.")
}

/**
 * One autofocus-area centre in the camera's authoritative live-view coordinate space.
 *
 * Coordinates are semantic values only. The shared Swift core owns Nikon operation codes,
 * transaction framing, and transport-specific containers.
 */
public data class CameraFocusPoint(
    /** Inclusive horizontal coordinate reported by the latest camera focus header. */
    public val x: Int,
    /** Inclusive vertical coordinate reported by the latest camera focus header. */
    public val y: Int,
) {
    init {
        require(x >= 0) { "Focus-point x must not be negative." }
        require(y >= 0) { "Focus-point y must not be negative." }
    }
}

/** Typed failures from [CameraSession.changeAfArea] and [CameraSession.resetFocusPoint]. */
public sealed class CameraFocusException(message: String) : Exception(message) {
    /** A focus command needs a connected camera session. */
    public data object NotConnected :
        CameraFocusException("Connect to a camera before changing the focus point.")

    /** The Swift protocol library was not bundled into the installed APK. */
    public data object CoreUnavailable :
        CameraFocusException("The shared camera core is unavailable in this app build.")

    /** Camera media owns the serialized command channel. */
    public data object MediaBusy :
        CameraFocusException("Close camera media before changing the focus point.")

    /** Current camera-owned focus dimensions or reset state are not authoritative yet. */
    public data object Unavailable :
        CameraFocusException("Camera focus metadata is not available yet.")

    /** The camera received and rejected the autofocus-area command. */
    public data object CommandRejected :
        CameraFocusException("The camera rejected the focus-point change.")

    /** The command channel failed before the camera confirmed the command. */
    public data object TransportFailed :
        CameraFocusException("The camera connection failed while changing the focus point.")
}

/**
 * A control session with one camera; the seam the Android shell talks to.
 *
 * Implementations own transport, protocol, and threading; the shell only
 * observes [state] and drives the lifecycle. Either the shared Swift core
 * (bridged via JNI) or a Kotlin port of it provides the production
 * implementation behind this interface.
 */
public interface CameraSession {
    /** Current connection state, updated as the session progresses. */
    public val state: StateFlow<CameraSessionState>

    /**
     * The granular operator-visible progress of the current connection.
     *
     * Transport-only and test sessions expose [CameraConnectionPhase.IDLE]
     * until they opt into this richer lifecycle.
     */
    public val connectionProgress: StateFlow<CameraConnectionProgress>
        get() = noCameraConnectionProgress

    /** Current movie-record lifecycle for this session. */
    public val recordingState: StateFlow<CameraRecordingState>

    /**
     * Recording exactly as the camera last reported it (live-view header or record events), or
     * `null` until it has. Never the optimistic [CameraRecordingState.STARTING]/
     * [CameraRecordingState.STOPPING] or a command's own target, so unknown stays unknown.
     */
    public val reportedRecording: StateFlow<Boolean?>
        get() = noReportedRecording

    /**
     * The live-view header's running timecode, frames included, observed from the session's own
     * live-view pump (no extra stream demand). `null` while the header says timecode is off, while no
     * header is being read, or once the session leaves [CameraSessionState.Connected]: never a frozen
     * counter. Sessions without a camera header (relay, capture card, test fakes) stay `null`.
     */
    public val liveTimecode: StateFlow<CameraTimecode?>
        get() = noLiveTimecode

    /**
     * The body's own remaining record time from the live-view header, in whole seconds (Swift
     * `PTPLiveViewFrame.remainingRecordTime`). The body reports it only while recording, so this
     * is `null` in standby, while no header is being read, and for sessions without a camera
     * header.
     */
    public val liveRemainingRecordTime: StateFlow<Duration?>
        get() = noLiveRemainingRecordTime

    /**
     * The latest display snapshot, including a session's pending control projection.
     *
     * Production sessions populate this after connection, then update it with
     * low-rate polling and debounced `DevicePropChanged` events. Transport-only
     * implementations expose an all-null snapshot.
     */
    public val cameraProperties: StateFlow<CameraPropertySnapshot>
        get() = noCameraProperties

    /**
     * Properties exactly as the camera last reported them. Pending command targets never enter
     * this flow. Sessions without an optimistic display projection can use [cameraProperties].
     */
    public val reportedCameraProperties: StateFlow<CameraPropertySnapshot>
        get() = cameraProperties

    /**
     * Activity/failure state for [cameraProperties]. A degraded readback does
     * not imply that [state] has disconnected.
     */
    public val propertyRefreshStatus: StateFlow<CameraPropertyRefreshStatus>
        get() = noCameraPropertyRefreshStatus

    /**
     * True after the first post-connect property bootstrap has finished (or
     * when this session does not perform a bootstrap).
     *
     * Production sessions set this false while the full AF/lens/focus/audio
     * burst runs, then true so the monitor can open live view. Transport-only
     * and demo sessions default to true so they never block the feed.
     */
    public val initialMonitorPropertiesReady: StateFlow<Boolean>
        get() = alwaysReadyInitialMonitorProperties

    /**
     * Latest real serialized PTP command round-trip duration.
     *
     * Null means unavailable and is restored on disconnect/session replacement;
     * implementations must never synthesize a latency value.
     */
    public val latestCommandRoundTripMilliseconds: StateFlow<Double?>
        get() = noCameraRoundTripMilliseconds

    /**
     * Camera-pushed PTP events from the active event channel.
     *
     * Production sessions use a bounded, non-blocking stream so slow UI
     * collectors cannot back up the camera socket. Implementations without an
     * event-capable transport expose an empty stream.
     */
    public val events: SharedFlow<CameraSessionEvent>
        get() = noCameraSessionEvents

    /**
     * Discovers and connects to a camera.
     *
     * Moves [state] through [CameraSessionState.Connecting] and ends at
     * [CameraSessionState.Connected] on success or back at
     * [CameraSessionState.Disconnected] when no camera is reachable.
     */
    public suspend fun connect()

    /**
     * Starts or stops movie recording on the connected camera.
     *
     * Implementations serialize this with their live-view and teardown work,
     * then update [recordingState] only after the camera accepts the command.
     * A failure is reported as a typed [CameraRecordingException].
     */
    @Throws(CameraRecordingException::class)
    public suspend fun setRecording(recording: Boolean)

    /** Explicit authority is checked again by native implementations at their queued boundary. */
    @Throws(CameraRecordingException::class)
    public suspend fun setRecording(recording: Boolean, admission: CameraCommandAdmission) {
        if (!admission.admits(this)) throw CameraRecordingException.CommandRejected
        setRecording(recording)
    }

    /**
     * Applies one human-readable [label] for a typed [control] on the connected
     * camera.
     *
     * Implementations must keep protocol encoding in their camera core and
     * serialize the write with recording, live-view, and teardown work. The
     * default is intentionally unsupported for transport-only implementations
     * that never opened a PTP control session.
     */
    @Throws(CameraControlException::class)
    public suspend fun applyControl(control: CameraControl, label: String) {
        throw CameraControlException.UnsupportedSelection
    }

    /** Source-bound counterpart of [applyControl]; direct consumers retain the original API. */
    @Throws(CameraControlException::class)
    public suspend fun applyControl(
        control: CameraControl, label: String, admission: CameraCommandAdmission,
    ) {
        if (!admission.admits(this)) throw CameraControlException.CommandRejected
        applyControl(control, label)
    }

    /**
     * Fires one still release when the body is in photo mode (AF-then-release
     * to the card). Activation-style: returning confirms the release started;
     * poll [pollStillRelease] between frames for completion. The protocol
     * operation stays behind the shared Swift boundary.
     */
    @Throws(CameraControlException::class)
    public suspend fun initiateStillCapture(preserveFocus: Boolean = false) {
        throw CameraControlException.UnsupportedSelection
    }

    /** One readiness poll while a still release is in flight. */
    public suspend fun pollStillRelease(): StillReleasePoll = StillReleasePoll.FAILED

    /**
     * Ends a bulb/time exposure or stops a running burst; frames captured so
     * far are kept. Refusals after a run already ended are expected.
     */
    @Throws(CameraControlException::class)
    public suspend fun terminateStillCapture() {
        throw CameraControlException.UnsupportedSelection
    }

    /**
     * Opens/closes the continuous-burst remote-mode bracket around a held
     * shutter press. The body's dials lock while it is open, so callers
     * bracket it as tightly as possible.
     */
    @Throws(CameraControlException::class)
    public suspend fun setStillBurstBracket(active: Boolean) {
        throw CameraControlException.UnsupportedSelection
    }

    /**
     * Enters remote mode and holds it until the session closes, so a dial body hands the values
     * its dials keep in PC camera mode ([NikonPcCameraMode]) to the app. Leaving remote mode
     * returns every app-set value to the dial positions, so the session never leaves it on its
     * own. Throws [CameraControlException.Refused] when the camera refuses (busy releasing,
     * focusing or recording).
     */
    @Throws(CameraControlException::class)
    public suspend fun holdRemoteMode() {
        throw CameraControlException.UnsupportedSelection
    }

    /**
     * Why the camera refused the last record start, most actionable first; empty after an
     * accepted start or when the camera gave no reason. Read it after
     * [CameraRecordingException.Refused] or a `CameraRefused` record receipt.
     */
    public val recordRefusal: List<RecordBlock>
        get() = emptyList()

    /**
     * Drives manual focus by [pulses] toward near or infinity (focus-by-wire).
     * Activation-style with a bounded readiness poll inside the native
     * session; classified outcomes come back rather than exceptions.
     */
    public suspend fun mfDrive(towardNear: Boolean, pulses: Int): MFDriveOutcome =
        MFDriveOutcome.Refused(rawResponseCode = 0)

    /**
     * The body's open capture state for [sort] (its own focus shift or interval timer run), or
     * null when the body lacks the operations. A non-null answer is how a shell learns the body
     * can run them.
     */
    public suspend fun openCaptureInfo(sort: NikonOpenCaptureSort): NikonOpenCaptureInfo? = null

    /**
     * Starts the body's own [sort] run from its menu settings. Frames arrive as
     * [CameraSessionEvent.StillCaptureCompleted]; the end as an `OpenCaptureComplete` event
     * ([NikonOpenCaptureCompletion.from]).
     */
    @Throws(NikonOpenCaptureRefusal::class)
    public suspend fun startOpenCapture(sort: NikonOpenCaptureSort): NikonOpenCaptureStart =
        throw NikonOpenCaptureRefusal(0x2005)

    /** Stops the body's open capture run; one that already ended counts as stopped. */
    @Throws(NikonOpenCaptureRefusal::class)
    public suspend fun stopOpenCapture() {
        throw NikonOpenCaptureRefusal(0x2005)
    }

    /** Established native owner for a shared Swift rack controller; unavailable sessions return null. */
    public val focusRackConnectionOwner: Long? get() = null

    /**
     * Seeds the instant-review baseline (the card's current object handles)
     * so the first post-capture diff has something to diff against.
     */
    public suspend fun seedInstantReviewBaseline(): Unit = Unit

    /**
     * The just-captured photo's object handle (the `ObjectAdded` handle, else
     * a post-capture baseline diff; JPEG/HEIF over NEF within one shot), or
     * `null` while the card hasn't listed it yet (caller retries within the
     * review window).
     */
    public suspend fun resolveNewestStillHandle(): Int? = null

    /** The camera's embedded thumbnail for one object, or `null`. */
    public suspend fun stillThumbnail(handle: Int): ByteArray? = null

    /**
     * The review's sharp image, streamed between live-view frames: the whole
     * JPEG/HEIF, or a NEF's largest embedded JPEG preview. Long-running;
     * abort via [cancelStillImageFetch].
     */
    public suspend fun stillFullImage(handle: Int): ByteArray? = null

    /** Aborts an in-flight [stillFullImage] at its next chunk boundary. */
    public fun cancelStillImageFetch() {}

    /**
     * Writes a 0–5 star rating to one captured object; returns the confirmed
     * star count, or `null` when the write was refused.
     */
    public suspend fun setStillRating(handle: Int, stars: Int): Int? = null

    /**
     * Moves the camera autofocus area to [point].
     *
     * Implementations serialize this with recording, property writes, media ownership, and
     * teardown. Rapid calls may be coalesced so only the newest waiting coordinate reaches the
     * camera. Protocol encoding must stay behind the shared Swift boundary.
     *
     * @return `true` only when the camera accepted this coordinate, or `false` when a newer call
     *   superseded it before native I/O.
     */
    @Throws(CameraFocusException::class)
    public suspend fun changeAfArea(point: CameraFocusPoint): Boolean {
        throw CameraFocusException.Unavailable
    }

    /** Refuses an expired source receipt before moving autofocus on another source. */
    @Throws(CameraFocusException::class)
    public suspend fun changeAfArea(
        point: CameraFocusPoint, admission: CameraCommandAdmission,
    ): Boolean {
        if (!admission.admits(this)) throw CameraFocusException.CommandRejected
        return changeAfArea(point)
    }

    /**
     * Moves the autofocus area to [point] with an explicit [style] instead of the operator's: a
     * focus pull asks for Cinematic (let continuous AF rack) or Instant (drive AF at each mark).
     * A session without styles moves the point as [changeAfArea] does.
     */
    @Throws(CameraFocusException::class)
    public suspend fun changeAfArea(point: CameraFocusPoint, style: TouchFocusStyle): Boolean =
        changeAfArea(point)

    /**
     * Sets what a later [changeAfArea] does besides moving the point: the operator's touch focus
     * style. The shared core applies it with the body's focus mode; it persists across reconnects
     * of this session. A session without autofocus ignores it.
     */
    public fun setTouchFocusStyle(style: TouchFocusStyle) {}

    /**
     * Starts the power zoom toward [direction] at a camera-menu [speed] (-5 to +5), or stops it
     * when [direction] is null ([NikonPowerZoom]). Accepted only means a power zoom lens is
     * mounted; the focal length readout shows whether it moved. Callers stop on every release.
     */
    @Throws(CameraFocusException::class)
    public suspend fun powerZoom(direction: PowerZoomDirection?, speed: Int) {
        throw CameraFocusException.Unavailable
    }

    /**
     * Recentres the autofocus area using the latest camera-owned dimensions and focus state.
     *
     * A subject-tracking reset may release tracking, wait for authoritative live-view headers,
     * recenter, and restore unchanged camera modes. It never starts tracking.
     */
    @Throws(CameraFocusException::class)
    public suspend fun resetFocusPoint() {
        throw CameraFocusException.Unavailable
    }

    /**
     * Requests one immediate, coalesced property refresh.
     *
     * Production implementations preserve any last-known values when a body
     * rejects a mode-dependent property; observe [propertyRefreshStatus] for
     * that non-terminal outcome. Transport-only implementations do no I/O.
     */
    public suspend fun refreshProperties(): Unit = Unit

    /**
     * Asks the session to read the camera's exposure indicator at a fast
     * needle cadence between regular property polls (the EV meter tool is
     * visible). No-op for sessions without a property poll loop.
     */
    public fun setExposureIndicatorFastPolling(active: Boolean) {}

    /** Tears down the session and returns [state] to [CameraSessionState.Disconnected]. */
    public suspend fun disconnect()
}
