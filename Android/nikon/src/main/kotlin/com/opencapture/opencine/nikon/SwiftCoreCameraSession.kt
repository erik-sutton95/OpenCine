package com.opencapture.opencine.nikon

import com.opencapture.opencine.core.CameraTimecode
import com.opencapture.opencine.vocabulary.ControlRefusal
import com.opencapture.opencine.vocabulary.RecordBlock
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.atomic.AtomicLong
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

private val defaultPtpIpInitiatorGuid: ByteArray
    get() = PtpIpInitiatorIdentity.guid

/**
 * The Nikon connection sequence selected by the Android startup flow.
 *
 * An unknown Wi-Fi camera must use [FIRST_TIME_PAIRING] directly. A saved
 * profile may use [SAVED_PROFILE]; [RESTORE_PROFILE_THEN_PAIRING] is reserved
 * for USB-C, where an app-control probe cannot disturb a Wi-Fi pairing wizard.
 */
public enum class PtpIpConnectionStrategy(internal val nativeValue: Int) {
    /** Reopen a camera-side profile that already knows this Android install. */
    SAVED_PROFILE(0),

    /** Create a Nikon profile without an app-control preflight probe. */
    FIRST_TIME_PAIRING(1),

    /** Restore a profile first, then pair only when it was specifically rejected. */
    RESTORE_PROFILE_THEN_PAIRING(2),
}

/** Injectable JNI seam for deterministic Android session lifecycle tests. */
internal interface SwiftCoreSessionBridge {
    val isAvailable: Boolean

    fun connect(host: String, connectionOwner: Long, listener: NikonNative.SessionListener)

    /** Starts PTP-IP with an explicit core-owned pairing strategy and initiator GUID. */
    fun connect(
        host: String,
        connectionOwner: Long,
        connectionStrategy: PtpIpConnectionStrategy,
        initiatorGuid: ByteArray,
        listener: NikonNative.SessionListener,
    ) {
        connect(host, connectionOwner, listener)
    }

    /** Starts the same Swift session layer over a platform-owned USB byte transport. */
    fun connectUsb(
        transport: UsbPtpTransport,
        host: String,
        cameraNameHint: String,
        connectionOwner: Long,
        listener: NikonNative.SessionListener,
    ) {
        listener.onFailed(CameraConnectionFailure.OTHER.wireCode, "USB-C camera support is unavailable in this core build.")
    }

    /** Starts USB PTP using the same strategy vocabulary as Wi-Fi PTP-IP. */
    fun connectUsb(
        transport: UsbPtpTransport,
        host: String,
        cameraNameHint: String,
        connectionOwner: Long,
        connectionStrategy: PtpIpConnectionStrategy,
        listener: NikonNative.SessionListener,
    ) {
        connectUsb(transport, host, cameraNameHint, connectionOwner, listener)
    }

    // Every session-scoped call names its connection owner: multicam holds one
    // native session per owner, and an unknown owner fails as NoSession. There
    // is deliberately no unowned "current session" entry point.

    fun startEventStream(connectionOwner: Long, listener: NikonNative.SessionEventListener)

    fun readProperty(connectionOwner: Long, code: Int): String?

    /** The read-only capability scan as text; null when unavailable. */
    fun capabilityScan(connectionOwner: Long, recording: Boolean): String? = null

    fun refreshPropertySnapshot(
        connectionOwner: Long,
        request: Int,
        recording: Boolean,
        propertyCode: Long,
    ): String?

    /** Latest real native command RTT, or null when the owner's session has none. */
    fun latestRoundTripMilliseconds(connectionOwner: Long): Double? = null

    fun setRecording(connectionOwner: Long, recording: Boolean): Int

    /** Raw `sessionRecordRefusal` wire for the last refused start; null when unknown. */
    fun recordRefusal(connectionOwner: Long): String? = null

    fun applyControl(connectionOwner: Long, control: CameraControl, label: String): Int

    fun initiateStillCapture(connectionOwner: Long, preserveFocus: Boolean): Int =
        NikonNative.RECORDING_COMMAND_TRANSPORT_FAILED

    fun pollStillRelease(connectionOwner: Long): Int = -2

    fun terminateStillCapture(connectionOwner: Long): Int =
        NikonNative.RECORDING_COMMAND_TRANSPORT_FAILED

    fun setStillBurstBracket(connectionOwner: Long, active: Boolean): Int =
        NikonNative.RECORDING_COMMAND_TRANSPORT_FAILED

    /** Raw `sessionHoldRemoteMode` result, in the `sessionApplyControl` codes. */
    fun holdRemoteMode(connectionOwner: Long): Int = NikonNative.CONTROL_COMMAND_UNSUPPORTED

    /** Raw `sessionMFDrive` outcome; -1 is the native no-session sentinel. */
    fun mfDrive(connectionOwner: Long, towardNear: Boolean, pulses: Int): Int = -1

    /** Raw `sessionStartOpenCapture` answer; -1 is the native no-session sentinel. */
    fun startOpenCapture(connectionOwner: Long, sort: Int): Long = -1L

    /** Raw `sessionStopOpenCapture` answer; -1 is the native no-session sentinel. */
    fun stopOpenCapture(connectionOwner: Long): Int = -1

    /** Native `"<condition> <shots> <seconds>"` wire, or null. */
    fun openCaptureInfo(connectionOwner: Long, sort: Int): String? = null

    fun requestActiveFocusRackStop(connectionOwner: Long) = Unit

    /** Moves the AF area; [style] decides whether the tap also drives autofocus. */
    fun changeAfArea(connectionOwner: Long, point: CameraFocusPoint, style: TouchFocusStyle): Int =
        NikonNative.FOCUS_COMMAND_UNAVAILABLE

    fun resetFocusPoint(connectionOwner: Long): Int = NikonNative.FOCUS_COMMAND_UNAVAILABLE

    /** Raw `sessionPowerZoom` result: direction 0 stop, 1 wide, 2 tele. */
    fun powerZoom(connectionOwner: Long, direction: Int, speed: Int): Int =
        NikonNative.FOCUS_COMMAND_UNAVAILABLE

    fun seedStillReviewBaseline(connectionOwner: Long): Int = -1

    fun resolveNewestStillHandle(connectionOwner: Long): Int = 0

    fun stillThumbnail(connectionOwner: Long, handle: Int): ByteArray? = null

    fun stillImage(connectionOwner: Long, handle: Int): ByteArray? = null

    fun cancelStillImage(connectionOwner: Long) = Unit

    fun setObjectRating(connectionOwner: Long, handle: Int, stars: Int): Int = -1

    /** Starts [connectionOwner]'s pump; a fake without one ends the stream at once. */
    fun startLiveView(connectionOwner: Long, listener: NikonNative.LiveFrameListener) {
        listener.onEnded()
    }

    fun stopLiveView(connectionOwner: Long) = Unit

    fun configureLiveView(connectionOwner: Long, request: SwiftLiveViewRequest): Boolean = false

    fun disconnect(connectionOwner: Long)

    data object Production : SwiftCoreSessionBridge {
        override val isAvailable: Boolean
            get() = NikonNative.isAvailable

        override fun connect(
            host: String,
            connectionOwner: Long,
            listener: NikonNative.SessionListener,
        ) {
            connect(
                host = host,
                connectionOwner = connectionOwner,
                connectionStrategy = PtpIpConnectionStrategy.RESTORE_PROFILE_THEN_PAIRING,
                initiatorGuid = defaultPtpIpInitiatorGuid,
                listener = listener,
            )
        }

        override fun connect(
            host: String,
            connectionOwner: Long,
            connectionStrategy: PtpIpConnectionStrategy,
            initiatorGuid: ByteArray,
            listener: NikonNative.SessionListener,
        ) {
            NikonNative.sessionConnect(
                host,
                connectionOwner,
                connectionStrategy.nativeValue,
                initiatorGuid,
                listener,
            )
        }

        override fun connectUsb(
            transport: UsbPtpTransport,
            host: String,
            cameraNameHint: String,
            connectionOwner: Long,
            listener: NikonNative.SessionListener,
        ) {
            connectUsb(
                transport = transport,
                host = host,
                cameraNameHint = cameraNameHint,
                connectionOwner = connectionOwner,
                connectionStrategy = PtpIpConnectionStrategy.RESTORE_PROFILE_THEN_PAIRING,
                listener = listener,
            )
        }

        override fun connectUsb(
            transport: UsbPtpTransport,
            host: String,
            cameraNameHint: String,
            connectionOwner: Long,
            connectionStrategy: PtpIpConnectionStrategy,
            listener: NikonNative.SessionListener,
        ) {
            NikonNative.sessionConnectUsb(
                transport.containingThrows(),
                host,
                cameraNameHint,
                connectionOwner,
                connectionStrategy.nativeValue,
                listener,
            )
        }

        override fun startEventStream(
            connectionOwner: Long,
            listener: NikonNative.SessionEventListener,
        ) {
            NikonNative.sessionStartEventStream(connectionOwner, listener)
        }

        override fun readProperty(connectionOwner: Long, code: Int): String? =
            NikonNative.sessionReadProperty(connectionOwner, code)

        override fun capabilityScan(connectionOwner: Long, recording: Boolean): String? =
            NikonNative.sessionCapabilityScan(connectionOwner, recording)

        override fun refreshPropertySnapshot(
            connectionOwner: Long,
            request: Int,
            recording: Boolean,
            propertyCode: Long,
        ): String? =
            NikonNative.sessionRefreshPropertySnapshot(
                connectionOwner,
                request,
                recording,
                propertyCode,
            )

        override fun latestRoundTripMilliseconds(connectionOwner: Long): Double? =
            NikonNative.sessionLatestRoundTripMilliseconds(connectionOwner)
                .takeIf { it.isFinite() && it > 0.0 }

        override fun setRecording(connectionOwner: Long, recording: Boolean): Int =
            NikonNative.sessionSetRecording(connectionOwner, recording)

        override fun recordRefusal(connectionOwner: Long): String? =
            NikonNative.sessionRecordRefusal(connectionOwner)

        override fun applyControl(
            connectionOwner: Long,
            control: CameraControl,
            label: String,
        ): Int = NikonNative.sessionApplyControl(connectionOwner, control.nativeSelector, label)

        override fun initiateStillCapture(connectionOwner: Long, preserveFocus: Boolean): Int =
            NikonNative.sessionInitiateStillCapture(connectionOwner, preserveFocus)

        override fun pollStillRelease(connectionOwner: Long): Int =
            NikonNative.sessionPollStillRelease(connectionOwner)

        override fun terminateStillCapture(connectionOwner: Long): Int =
            NikonNative.sessionTerminateStillCapture(connectionOwner)

        override fun setStillBurstBracket(connectionOwner: Long, active: Boolean): Int =
            NikonNative.sessionSetStillBurstBracket(connectionOwner, active)

        override fun holdRemoteMode(connectionOwner: Long): Int =
            NikonNative.sessionHoldRemoteMode(connectionOwner)

        override fun mfDrive(connectionOwner: Long, towardNear: Boolean, pulses: Int): Int =
            NikonNative.sessionMFDrive(connectionOwner, towardNear, pulses)

        override fun startOpenCapture(connectionOwner: Long, sort: Int): Long =
            NikonNative.sessionStartOpenCapture(connectionOwner, sort)

        override fun stopOpenCapture(connectionOwner: Long): Int =
            NikonNative.sessionStopOpenCapture(connectionOwner)

        override fun openCaptureInfo(connectionOwner: Long, sort: Int): String? =
            NikonNative.sessionOpenCaptureInfo(connectionOwner, sort)

        override fun requestActiveFocusRackStop(connectionOwner: Long) {
            NikonNative.sessionRequestActiveFocusRackStop(connectionOwner)
        }

        override fun changeAfArea(
            connectionOwner: Long, point: CameraFocusPoint, style: TouchFocusStyle,
        ): Int =
            NikonNative.sessionChangeAfAreaWithStyle(
                connectionOwner, point.x, point.y, style.nativeValue,
            )

        override fun resetFocusPoint(connectionOwner: Long): Int =
            NikonNative.sessionResetFocusPoint(connectionOwner)

        override fun powerZoom(connectionOwner: Long, direction: Int, speed: Int): Int =
            NikonNative.sessionPowerZoom(connectionOwner, direction, speed)

        override fun seedStillReviewBaseline(connectionOwner: Long): Int =
            NikonNative.sessionSeedStillReviewBaseline(connectionOwner)

        override fun resolveNewestStillHandle(connectionOwner: Long): Int =
            NikonNative.sessionResolveNewestStillHandle(connectionOwner)

        override fun stillThumbnail(connectionOwner: Long, handle: Int): ByteArray? =
            NikonNative.sessionThumbnail(connectionOwner, handle)

        override fun stillImage(connectionOwner: Long, handle: Int): ByteArray? =
            NikonNative.sessionStillImage(connectionOwner, handle)

        override fun cancelStillImage(connectionOwner: Long) {
            NikonNative.sessionCancelStillImage(connectionOwner)
        }

        override fun setObjectRating(connectionOwner: Long, handle: Int, stars: Int): Int =
            NikonNative.sessionSetObjectRating(connectionOwner, handle, stars)

        override fun startLiveView(connectionOwner: Long, listener: NikonNative.LiveFrameListener) {
            NikonNative.sessionStartLiveView(connectionOwner, listener)
        }

        override fun stopLiveView(connectionOwner: Long) {
            NikonNative.sessionStopLiveView(connectionOwner)
        }

        override fun configureLiveView(
            connectionOwner: Long,
            request: SwiftLiveViewRequest,
        ): Boolean =
            NikonNative.isAvailable &&
                NikonNative.sessionConfigureLiveView(
                    connectionOwner = connectionOwner,
                    imageSize = request.imageSize,
                    compression = request.compression,
                    frameIntervalNanoseconds = request.frameIntervalNanoseconds,
                )

        override fun disconnect(connectionOwner: Long) {
            NikonNative.sessionDisconnect(connectionOwner)
        }
    }
}

/** Stable semantic selector mirrored by `AndroidCameraControlWire` in Swift. */
private val CameraControl.nativeSelector: Int
    get() =
        when (this) {
            CameraControl.ISO -> 0
            CameraControl.SHUTTER -> 1
            CameraControl.IRIS -> 2
            CameraControl.WHITE_BALANCE -> 3
            CameraControl.FOCUS_MODE -> 4
            CameraControl.FOCUS_AREA -> 5
            CameraControl.FOCUS_SUBJECT -> 6
            CameraControl.EXPOSURE_MODE -> 7
            CameraControl.AUDIO_SENSITIVITY -> 8
            CameraControl.AUDIO_INPUT -> 9
            CameraControl.WIND_FILTER -> 10
            CameraControl.ATTENUATOR -> 11
            CameraControl.AUDIO_32_BIT_FLOAT -> 12
            CameraControl.BASE_ISO -> 13
            CameraControl.SHUTTER_MODE -> 14
            CameraControl.SHUTTER_LOCK -> 15
            CameraControl.WHITE_BALANCE_TINT -> 16
            CameraControl.RESOLUTION_FRAMERATE -> 17
            CameraControl.CODEC -> 18
            CameraControl.VIBRATION_REDUCTION -> 19
            CameraControl.ELECTRONIC_VR -> 20
            CameraControl.ISO_AUTO -> 21
            CameraControl.STILL_ISO -> 22
            CameraControl.STILL_ISO_AUTO -> 23
            CameraControl.STILL_SHUTTER -> 24
            CameraControl.STILL_IRIS -> 25
            CameraControl.STILL_DRIVE -> 26
            CameraControl.STILL_FOCUS_MODE -> 27
            CameraControl.STILL_FOCUS_AREA -> 28
            CameraControl.STILL_FOCUS_SUBJECT -> 29
            CameraControl.STILL_METER -> 30
            CameraControl.STILL_IMAGE_AREA -> 31
            CameraControl.STILL_IMAGE_SIZE -> 32
            CameraControl.STILL_QUALITY -> 33
            CameraControl.STILL_RAW_COMPRESSION -> 34
            CameraControl.STILL_USER_MODE_PROGRAM -> 35
            CameraControl.STILL_PICTURE_CONTROL -> 36
            CameraControl.MOVIE_TONE -> 37
            // 60 onward: the movie AF block (Swift `AndroidCameraControlWire`).
            CameraControl.MOVIE_AF_SPEED -> 60
            CameraControl.MOVIE_AF_SPEED_APPLY -> 61
            CameraControl.MOVIE_AF_TRACKING_SENSITIVITY -> 62
            // 64: Focus Punch, in the focus block from 60 (Swift `AndroidCameraControlWire`).
            CameraControl.FOCUS_PUNCH -> 64
            // 65: Hi-Res Zoom, in the focus and zoom block from 60 (Swift `AndroidCameraControlWire`).
            CameraControl.HI_RES_ZOOM -> 65
            CameraControl.EXPOSURE_COMPENSATION -> 38
            CameraControl.STILL_EXPOSURE_COMPENSATION -> 39
            // 80 onward: the timecode block (Swift `AndroidCameraControlWire`).
            CameraControl.RECORD_TIMECODE -> 80
            CameraControl.TIMECODE_COUNT_UP -> 81
            CameraControl.TIMECODE_DROP_FRAME -> 82
            CameraControl.TIMECODE_ORIGIN -> 83
            // 70 and up: lane L10 (#451); lower numbers are taken or reserved by other lanes.
            CameraControl.MOVIE_RECORD_SLOT -> 70
        }

/**
 * Production [CameraSession] backed by the shared Swift core's PTP-IP
 * protocol/session layer over JNI: connect drives the Init handshake plus the
 * Nikon open/pair/identify sequence inside the `.so`, and property reads are
 * decoded by the core's codecs. This class is only state plumbing; no
 * protocol logic lives on the Kotlin side.
 *
 * @property host Numeric IPv4 camera address (from NSD discovery, the fixed
 *   camera-AP host, or a debug intent extra), or a privacy-safe USB host key.
 * @property phaseLogger Optional sink for progress phases (name + detail),
 *   e.g. logcat in the debug probe. Called on a background thread.
 */
class SwiftCoreCameraSession internal constructor(
    private val host: String,
    private val phaseLogger: (String, String) -> Unit,
    private val core: SwiftCoreSessionBridge,
    private val propertyRefreshScope: CoroutineScope =
        CoroutineScope(SupervisorJob() + Dispatchers.Default),
    private val propertyRefreshDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val propertyPollIntervalMillis: Long = PROPERTY_POLL_INTERVAL_MILLIS,
    private val evIndicatorPollIntervalMillis: Long = EV_INDICATOR_POLL_INTERVAL_MILLIS,
    private val selectorPollIntervalMillis: Long = SELECTOR_POLL_INTERVAL_MILLIS,
    private val propertyEventDebounceMillis: Long = PROPERTY_EVENT_DEBOUNCE_MILLIS,
    private val automaticallyRefreshProperties: Boolean = true,
    usbTransport: UsbPtpTransport? = null,
    private val usbReopener: UsbPtpTransportReopener? = null,
    private val cameraNameHint: String? = null,
    private val connectionStrategy: PtpIpConnectionStrategy =
        PtpIpConnectionStrategy.RESTORE_PROFILE_THEN_PAIRING,
    initiatorGuid: ByteArray = defaultPtpIpInitiatorGuid,
    private val cameraCommandDispatcher: CoroutineDispatcher = Dispatchers.IO,
) : CameraSession {
    private val initiatorGuid: ByteArray = initiatorGuid.copyOf()
    private var usbTransport: UsbPtpTransport? = usbTransport

    init {
        require(initiatorGuid.size == INITIATOR_GUID_BYTE_COUNT) {
            "A PTP-IP initiator GUID must contain exactly $INITIATOR_GUID_BYTE_COUNT bytes."
        }
    }

    /** Production session binding the Kotlin shell to the shared Swift facade. */
    public constructor(
        host: String,
        phaseLogger: (String, String) -> Unit = { _, _ -> },
    ) : this(host, phaseLogger, SwiftCoreSessionBridge.Production)

    /** Production Wi-Fi session with an explicit Android pairing strategy and initiator GUID. */
    public constructor(
        host: String,
        connectionStrategy: PtpIpConnectionStrategy,
        initiatorGuid: ByteArray,
        phaseLogger: (String, String) -> Unit = { _, _ -> },
    ) : this(
        host = host,
        phaseLogger = phaseLogger,
        core = SwiftCoreSessionBridge.Production,
        connectionStrategy = connectionStrategy,
        initiatorGuid = initiatorGuid,
    )

    /** Production USB-C session using a claimed Android PTP byte transport. */
    public constructor(
        host: String,
        cameraNameHint: String,
        usbTransport: UsbPtpTransport,
        usbReopener: UsbPtpTransportReopener? = null,
        phaseLogger: (String, String) -> Unit = { _, _ -> },
    ) : this(
        host = host,
        phaseLogger = phaseLogger,
        core = SwiftCoreSessionBridge.Production,
        usbTransport = usbTransport,
        usbReopener = usbReopener,
        cameraNameHint = cameraNameHint,
    )

    /** Production USB-C session with an explicit profile-restoration strategy. */
    public constructor(
        host: String,
        cameraNameHint: String,
        usbTransport: UsbPtpTransport,
        connectionStrategy: PtpIpConnectionStrategy,
        usbReopener: UsbPtpTransportReopener? = null,
        phaseLogger: (String, String) -> Unit = { _, _ -> },
    ) : this(
        host = host,
        phaseLogger = phaseLogger,
        core = SwiftCoreSessionBridge.Production,
        usbTransport = usbTransport,
        usbReopener = usbReopener,
        cameraNameHint = cameraNameHint,
        connectionStrategy = connectionStrategy,
    )

    private val _state = MutableStateFlow<CameraSessionState>(CameraSessionState.Disconnected)
    override val state: StateFlow<CameraSessionState> = _state.asStateFlow()

    private val _connectionProgress = MutableStateFlow(CameraConnectionProgress())
    override val connectionProgress: StateFlow<CameraConnectionProgress> =
        _connectionProgress.asStateFlow()

    private val attemptLock = Any()
    private var nextAttempt = 0L
    private var activeAttempt: Long? = null
    /** Opaque native owner for [activeAttempt], unique across session instances. */
    private var activeConnectionOwner: Long? = null

    /**
     * The native connection owner every facade call from this session is
     * addressed to, or null with no attempt. Media surfaces that talk to the
     * facade directly pass this too; nothing falls back to another camera.
     */
    val connectionOwner: Long?
        get() = synchronized(attemptLock) { activeConnectionOwner }

    override val focusRackConnectionOwner: Long?
        get() = synchronized(attemptLock) {
            if (core.isAvailable && _state.value is CameraSessionState.Connected) {
                activeConnectionOwner
            } else null
        }

    private val _recordingState = MutableStateFlow(CameraRecordingState.STANDBY)
    override val recordingState: StateFlow<CameraRecordingState> = _recordingState.asStateFlow()

    private val _reportedRecording = MutableStateFlow<Boolean?>(null)
    override val reportedRecording: StateFlow<Boolean?> = _reportedRecording.asStateFlow()

    private val _liveTimecode = MutableStateFlow<CameraTimecode?>(null)
    override val liveTimecode: StateFlow<CameraTimecode?> = _liveTimecode.asStateFlow()
    private val _liveRemainingRecordTime = MutableStateFlow<Duration?>(null)
    override val liveRemainingRecordTime: StateFlow<Duration?> = _liveRemainingRecordTime.asStateFlow()

    private val _cameraProperties = MutableStateFlow(CameraPropertySnapshot())
    override val cameraProperties: StateFlow<CameraPropertySnapshot> = _cameraProperties.asStateFlow()

    private val _reportedCameraProperties = MutableStateFlow(CameraPropertySnapshot())
    override val reportedCameraProperties: StateFlow<CameraPropertySnapshot> = _reportedCameraProperties.asStateFlow()

    private val _propertyRefreshStatus =
        MutableStateFlow<CameraPropertyRefreshStatus>(CameraPropertyRefreshStatus.Idle)
    override val propertyRefreshStatus: StateFlow<CameraPropertyRefreshStatus> =
        _propertyRefreshStatus.asStateFlow()

    private val _initialMonitorPropertiesReady = MutableStateFlow(false)
    override val initialMonitorPropertiesReady: StateFlow<Boolean> =
        _initialMonitorPropertiesReady.asStateFlow()

    private val _latestCommandRoundTripMilliseconds = MutableStateFlow<Double?>(null)
    override val latestCommandRoundTripMilliseconds: StateFlow<Double?> =
        _latestCommandRoundTripMilliseconds.asStateFlow()

    /** Serializes poll, manual, and event-triggered refresh work into one JNI call at a time. */
    private val propertyRefreshMutex = Mutex()

    /** Guards refresh job replacement and the coalesced event property queue. */
    private val propertyRefreshJobLock = Any()
    private var propertyPollingJob: Job? = null
    private var eventPropertyRefreshJob: Job? = null
    private val pendingEventPropertyCodes = LinkedHashSet<Long>()

    private val _events =
        MutableSharedFlow<CameraSessionEvent>(
            replay = 0,
            extraBufferCapacity = EVENT_BUFFER_CAPACITY,
            onBufferOverflow = BufferOverflow.DROP_OLDEST,
        )
    override val events: SharedFlow<CameraSessionEvent> = _events.asSharedFlow()

    /**
     * Serializes camera-changing commands with each other and with disconnect,
     * so an in-flight JNI call never races teardown or a competing record /
     * property-control transaction.
     */
    private val cameraCommandMutex = Mutex()

    /** Newer tap generations invalidate coordinates still waiting for native work. */
    private val focusRequestVersion = AtomicLong()

    /** The operator's touch focus style, sent with every AF tap; survives reconnects. */
    @Volatile private var touchFocusStyle: TouchFocusStyle = TouchFocusStyle.AUTO

    /**
     * The iOS shell defers camera-header readback for 1.5 seconds after an app
     * record command. The Android facade does the same: some bodies publish a
     * stale live-view header for a few frames after accepting the operation.
     */
    @Volatile private var ignoreLiveRecordingStateUntilNanos: Long = 0L
    /**
     * False once a live-view header arrives without record state (first-generation Z bodies).
     * Such a body reports recording only through its record events and, when none arrives
     * during a command, the camera's OK to that command.
     */
    @Volatile private var liveHeaderReportsRecording = true
    /** Throttles LV hot-path RTT publishes (see [updateRoundTripMeasurement]). */
    @Volatile private var lastRoundTripPublishNanos: Long = 0L

    /** Incremented only by authoritative camera record events. */
    @Volatile private var cameraRecordingEventVersion: Long = 0L

    /** True while the monitor's EV meter tool wants fast needle reads. */
    @Volatile private var evIndicatorFastPolling = false

    override fun setExposureIndicatorFastPolling(active: Boolean) {
        evIndicatorFastPolling = active
    }

    /**
     * Live-view frames from the Swift core's pump. Collect only while the
     * session is [CameraSessionState.Connected]; collection starts live view
     * on the camera and cancelling it sends `EndLiveView` (never leave the
     * body streaming to a hidden feed; the heat-audit rule).
     */
    val liveFrames: LiveFrameSource =
        SwiftCoreLiveFrameSource(
            available = { core.isAvailable },
            start = { listener ->
                // No owner = no session: end at once, exactly as Swift does
                // for an unknown owner, instead of reaching another camera.
                connectionOwner?.let { core.startLiveView(it, listener) } ?: listener.onEnded()
            },
            stop = { connectionOwner?.let(core::stopLiveView) },
            configurePreview = { request ->
                connectionOwner?.let { core.configureLiveView(it, request) } ?: false
            },
            onRecordingState = ::applyLiveHeaderRecordingState,
            onTimecode = ::applyLiveTimecode,
            onRemainingRecordTime = ::applyLiveRemainingRecordTime,
            onCommandRoundTrip = { updateRoundTripMeasurement() },
            onStreamExhausted = ::markLiveViewStreamExhausted,
            onFailurePhase = { phase -> phaseLogger(phase, "") },
        )

    /**
     * Connects and suspends until the session is [CameraSessionState.Connected]
     * or back at [CameraSessionState.Disconnected]. A missing native library
     * (APK built without `just android-core`) stays disconnected without
     * crashing.
     */
    override suspend fun connect() {
        if (!core.isAvailable) return
        val attempt = beginAttempt() ?: return
        val connectionOwner = connectionOwnerFor(attempt) ?: return
        try {
            val listener =
                object : NikonNative.SessionListener {
                    override fun onPhase(phase: String, detail: String) {
                        if (isCurrentAttempt(attempt)) {
                            publishNativeConnectionPhase(phase, detail)
                        }
                    }

                    override fun onConnected(name: String, model: String, serialNumber: String) {
                        if (
                            updateAttempt(
                                attempt,
                                CameraSessionState.Connected(
                                    CameraIdentity(name, model, serialNumber),
                                ),
                            )
                        ) {
                            _connectionProgress.value =
                                CameraConnectionProgress(CameraConnectionPhase.CONNECTED, name)
                            ignoreLiveRecordingStateUntilNanos = 0L
                            cameraRecordingEventVersion = 0L
                            _recordingState.value = CameraRecordingState.STANDBY
                            _reportedRecording.value = null
                            liveHeaderReportsRecording = true
                            _liveTimecode.value = null
                            _liveRemainingRecordTime.value = null
                            _cameraProperties.value = _cameraProperties.value.retainingCaptureMode()
                            _reportedCameraProperties.value = CameraPropertySnapshot()
                            _propertyRefreshStatus.value = CameraPropertyRefreshStatus.Idle
                            (liveFrames as? SwiftCoreLiveFrameSource)?.noteSessionConnected()
                            updateRoundTripMeasurement()
                            startEventStream(attempt)
                            if (automaticallyRefreshProperties) {
                                startPropertyRefresh(attempt)
                            }
                        }
                    }

                    override fun onFailed(failure: Int, message: String) {
                        if (updateAttempt(attempt, CameraSessionState.Disconnected)) {
                            ignoreLiveRecordingStateUntilNanos = 0L
                            cameraRecordingEventVersion = 0L
                            _recordingState.value = CameraRecordingState.STANDBY
                            _reportedRecording.value = null
                            liveHeaderReportsRecording = true
                            _liveTimecode.value = null
                            _liveRemainingRecordTime.value = null
                            stopPropertyRefresh(clearSnapshot = true)
                            _latestCommandRoundTripMilliseconds.value = null
                            _connectionProgress.value =
                                CameraConnectionProgress(
                                    CameraConnectionPhase.FAILED,
                                    message,
                                    CameraConnectionFailure.fromWire(failure),
                                )
                            // Closed failure token only; free-form [message] never enters
                            // the diagnostic event store (mapped by AndroidDiagnosticEvent.fromPhase).
                            phaseLogger(sessionFailurePhaseToken(), message)
                        }
                    }
            }
            if (usbTransport == null) {
                core.connect(host, connectionOwner, connectionStrategy, initiatorGuid, listener)
            } else {
                val transport = preparedUsbTransport(attempt) ?: return
                core.connectUsb(
                    transport = transport,
                    host = host,
                    cameraNameHint = cameraNameHint.orEmpty(),
                    connectionOwner = connectionOwner,
                    connectionStrategy = connectionStrategy,
                    listener = listener,
                )
            }
            _state.first { it !is CameraSessionState.Connecting || !isCurrentAttempt(attempt) }
            clearCompletedConnectionAttempt(attempt)
        } catch (error: CancellationException) {
            cancelAttempt(attempt)
            throw error
        } catch (error: Exception) {
            val message = error.message ?: "Camera connection failed."
            _connectionProgress.value = CameraConnectionProgress(CameraConnectionPhase.FAILED, message)
            phaseLogger(sessionFailurePhaseToken(), message)
            cancelAttempt(attempt)
        }
    }

    /** Closed phase token distinguishing USB PTP vs Wi‑Fi PTP-IP session failures. */
    private fun sessionFailurePhaseToken(): String =
        if (usbTransport != null) "failed.usb" else "failed.ptp"

    /**
     * Returns a live USB transport for this attempt, re-opening the interface
     * when the previous one was closed by an event-channel failure.
     *
     * A closed handle handed back to JNI fails in ~1 ms (issue #315).
     */
    private fun preparedUsbTransport(attempt: Long): UsbPtpTransport? {
        val current = usbTransport ?: return null
        if (!current.isClosed()) return current
        val reopener = usbReopener
        if (reopener == null) {
            failClosedUsbReconnect(
                attempt,
                "usb.reconnect.closedTransport",
                "The USB-C camera connection was already closed.",
            )
            return null
        }
        return when (val opened = reopener.reopen()) {
            is UsbPtpOpenResult.Opened -> {
                usbTransport = opened.transport
                opened.transport
            }
            is UsbPtpOpenResult.Rejected -> {
                failClosedUsbReconnect(attempt, "failed.usb", opened.message)
                null
            }
        }
    }

    private fun failClosedUsbReconnect(attempt: Long, phase: String, message: String) {
        val shouldLog =
            synchronized(attemptLock) {
                if (activeAttempt != attempt) return
                activeAttempt = null
                activeConnectionOwner = null
                _state.value = CameraSessionState.Disconnected
                _connectionProgress.value =
                    CameraConnectionProgress(CameraConnectionPhase.FAILED, message)
                true
            }
        if (!shouldLog) return
        phaseLogger(phase, "")
        if (phase != "failed.usb") phaseLogger("failed.usb", message)
    }

    /**
     * Reads one camera property (see `NikonNative.PROP_*`), decoded by the Swift
     * core. Null until connected or when the camera rejects the read.
     */
    suspend fun readProperty(code: Int): String? =
        if (_state.value is CameraSessionState.Connected) {
            connectionOwner?.let { owner ->
                withContext(Dispatchers.IO) { core.readProperty(owner, code) }
            }
        } else {
            null
        }

    /**
     * Runs the read-only capability scan of the connected camera for a diagnostics export:
     * DeviceInfo, the vendor operation and property lists and one descriptor per property, as
     * text. Reads nothing while [recording] (the report says so). Null until connected.
     */
    suspend fun capabilityScan(recording: Boolean): String? =
        if (_state.value is CameraSessionState.Connected) {
            connectionOwner?.let { owner ->
                withContext(Dispatchers.IO) { core.capabilityScan(owner, recording) }
            }
        } else {
            null
        }

    /**
     * Requests a bounded immediate semantic camera-property refresh. Existing
     * values survive a body-specific unsupported field; inspect
     * [propertyRefreshStatus] for that non-terminal result.
     */
    override suspend fun refreshProperties() {
        val attempt = connectedAttempt()
        if (attempt == null) {
            _propertyRefreshStatus.value =
                CameraPropertyRefreshStatus.Degraded(CameraPropertyRefreshFailure.NOT_CONNECTED)
            return
        }
        refreshCameraProperties(
            attempt = attempt,
            request = NikonNative.PROPERTY_REFRESH_BOOTSTRAP,
            propertyCode = 0L,
        )
    }

    /**
     * Sends the Nikon movie-record operation through Swift and updates the
     * state flow only after that command is accepted by the camera. Once a
     * command begins it runs non-cancellably: cancelling the Compose scope
     * cannot leave the shell reporting an old state after a native operation
     * already reached the body.
     */
    @Volatile private var _recordRefusal: List<RecordBlock> = emptyList()

    override val recordRefusal: List<RecordBlock>
        get() = _recordRefusal

    override suspend fun setRecording(recording: Boolean) {
        setRecordingAdmitted(recording, null)
    }

    override suspend fun setRecording(recording: Boolean, admission: CameraCommandAdmission) {
        setRecordingAdmitted(recording, admission)
    }

    private suspend fun setRecordingAdmitted(
        recording: Boolean, admission: CameraCommandAdmission?,
    ) {
        // A shared Swift runner prepares runs directly, so stop the native current run
        // before waiting for this Kotlin command mutex.
        if (!recording && admits(admission)) {
            connectionOwner?.let(core::requestActiveFocusRackStop)
        }
        cameraCommandMutex.withLock {
            if (!admits(admission)) throw CameraRecordingException.CommandRejected
            if (_state.value !is CameraSessionState.Connected) {
                throw CameraRecordingException.NotConnected
            }
            if (!core.isAvailable) {
                throw CameraRecordingException.CoreUnavailable
            }

            val target = if (recording) CameraRecordingState.RECORDING else CameraRecordingState.STANDBY
            if (_recordingState.value == target) return

            val rollback = if (recording) CameraRecordingState.STANDBY else CameraRecordingState.RECORDING
            val eventVersionAtCommandStart = cameraRecordingEventVersion
            _recordingState.value =
                if (recording) CameraRecordingState.STARTING else CameraRecordingState.STOPPING
            // Suppress a stale live-view header both while the command is
            // queued behind a frame read and during the body handoff after it.
            ignoreLiveRecordingStateUntilNanos = Long.MAX_VALUE

            try {
                var refusal: List<RecordBlock> = emptyList()
                val nativeResult =
                    withContext(cameraCommandDispatcher + NonCancellable) {
                        if (!admits(admission)) throw CameraRecordingException.CommandRejected
                        val owner = connectionOwner
                        val result = owner?.let { core.setRecording(it, recording) }
                            ?: NikonNative.RECORDING_COMMAND_NO_SESSION
                        // Swift read the reason during the refused start; fetch it on the same
                        // serialized channel before another command can replace it.
                        if (recording && owner != null && result == NikonNative.RECORDING_COMMAND_REJECTED) {
                            refusal = core.recordRefusal(owner)
                                ?.let(CameraPropertySnapshotWire::recordBlocks)
                                .orEmpty()
                        }
                        result
                    }
                updateRoundTripMeasurement(force = true)
                if (recording) _recordRefusal = refusal
                if (refusal.isNotEmpty()) throw CameraRecordingException.Refused(refusal)
                nativeResult.throwIfRecordingCommandFailed()
                if (
                    cameraRecordingEventVersion == eventVersionAtCommandStart &&
                        _state.value is CameraSessionState.Connected
                ) {
                    _recordingState.value = target
                    // No header will ever say so on a first-generation body, and no record
                    // event arrived: the camera's OK is its report.
                    if (!liveHeaderReportsRecording) _reportedRecording.value = recording
                    ignoreLiveRecordingStateUntilNanos =
                        System.nanoTime() + RECORDING_READBACK_GRACE_NANOS
                } else {
                    // A PTP event arrived while the command crossed JNI. It
                    // is more authoritative than this local command result.
                    ignoreLiveRecordingStateUntilNanos = 0L
                }
            } catch (error: CameraRecordingException) {
                if (
                    cameraRecordingEventVersion == eventVersionAtCommandStart &&
                        _state.value is CameraSessionState.Connected
                ) {
                    _recordingState.value = rollback
                }
                ignoreLiveRecordingStateUntilNanos = 0L
                throw error
            } catch (_: Throwable) {
                if (
                    cameraRecordingEventVersion == eventVersionAtCommandStart &&
                        _state.value is CameraSessionState.Connected
                ) {
                    _recordingState.value = rollback
                }
                ignoreLiveRecordingStateUntilNanos = 0L
                throw CameraRecordingException.TransportFailed
            }
        }
    }

    /**
     * Applies a typed human-readable camera-control selection through the Swift
     * core. Kotlin passes no PTP property bytes: Swift validates [label],
     * selects the Nikon property write(s), and serializes them with live view.
     */
    override suspend fun applyControl(control: CameraControl, label: String) {
        applyControlAdmitted(control, label, null)
    }

    override suspend fun applyControl(
        control: CameraControl, label: String, admission: CameraCommandAdmission,
    ) {
        applyControlAdmitted(control, label, admission)
    }

    private suspend fun applyControlAdmitted(
        control: CameraControl, label: String, admission: CameraCommandAdmission?,
    ) {
        cameraCommandMutex.withLock {
            if (!admits(admission)) throw CameraControlException.CommandRejected
            if (_state.value !is CameraSessionState.Connected) {
                throw CameraControlException.NotConnected
            }
            if (!core.isAvailable) {
                throw CameraControlException.CoreUnavailable
            }

            // Optimistic tile update (iOS `applyPickerValue`): reflect the operator's pick in the
            // displayed snapshot the instant the write starts, so the bottom-bar tile moves now
            // instead of after the facade's blocking write + readback confirm. Done under the
            // command lock so a concurrent property poll can't interleave a stale value, and only
            // once the caller's drain has already skipped no-op writes (so this never masks a value
            // the body would reject). The confirm stays authoritative: the caller's
            // refreshProperties() reconciles this to the readback on success, and reverts it on a
            // rejected write (see the drain's failure path).
            val previousSnapshot = _cameraProperties.value
            val optimisticSnapshot = previousSnapshot.withOptimisticControlValue(control, label)
            if (optimisticSnapshot != previousSnapshot) {
                _cameraProperties.value = optimisticSnapshot
            }

            try {
                val writeStartedNanos = System.nanoTime()
                val nativeResult =
                    withContext(cameraCommandDispatcher + NonCancellable) {
                        if (!admits(admission)) throw CameraControlException.CommandRejected
                        connectionOwner?.let { core.applyControl(it, control, label) }
                            ?: NikonNative.CONTROL_COMMAND_NO_SESSION
                    }
                // A body can sit on a property write for seconds (e.g. a focus-mode
                // motor handoff) while it holds the transaction gate; and with it
                // the feed and every queued write. Leave a trace so "the app stalled"
                // reports become attributable to the property that stalled.
                val writeMillis = (System.nanoTime() - writeStartedNanos) / 1_000_000L
                if (writeMillis > SLOW_WRITE_THRESHOLD_MILLIS) {
                    phaseLogger("propertyWriteSlow", "$control ${writeMillis}ms")
                }
                updateRoundTripMeasurement(force = true)
                nativeResult.throwIfControlCommandFailed()
            } catch (error: CameraControlException) {
                // Rejected write: undo the optimistic value so the tile snaps back to what the
                // camera actually holds (no poll runs concurrently; the write held the mutex).
                _cameraProperties.value = previousSnapshot
                throw error
            } catch (_: Throwable) {
                _cameraProperties.value = previousSnapshot
                throw CameraControlException.TransportFailed
            }
        }
    }

    /**
     * Fires one still release through the Swift core, serialized with every
     * other camera command. The release itself is activation-style; poll
     * [pollStillRelease] for completion.
     */
    override suspend fun initiateStillCapture(preserveFocus: Boolean) {
        runStillCommand { owner -> core.initiateStillCapture(owner, preserveFocus) }
    }

    override suspend fun pollStillRelease(): StillReleasePoll {
        cameraCommandMutex.withLock {
            if (_state.value !is CameraSessionState.Connected || !core.isAvailable) {
                return StillReleasePoll.FAILED
            }
            val raw =
                try {
                    withContext(Dispatchers.IO + NonCancellable) {
                        connectionOwner?.let(core::pollStillRelease) ?: -1
                    }
                } catch (_: Throwable) {
                    return StillReleasePoll.FAILED
                }
            return when (raw) {
                0 -> StillReleasePoll.COMPLETE
                1 -> StillReleasePoll.IN_PROGRESS
                2 -> StillReleasePoll.OPEN_SHUTTER
                else -> StillReleasePoll.FAILED
            }
        }
    }

    override suspend fun terminateStillCapture() {
        runStillCommand(core::terminateStillCapture)
    }

    override suspend fun setStillBurstBracket(active: Boolean) {
        runStillCommand { owner -> core.setStillBurstBracket(owner, active) }
    }

    override suspend fun holdRemoteMode() {
        cameraCommandMutex.withLock {
            if (_state.value !is CameraSessionState.Connected) {
                throw CameraControlException.NotConnected
            }
            if (!core.isAvailable) {
                throw CameraControlException.CoreUnavailable
            }
            val nativeResult =
                try {
                    withContext(cameraCommandDispatcher + NonCancellable) {
                        connectionOwner?.let(core::holdRemoteMode) ?: NikonNative.CONTROL_COMMAND_NO_SESSION
                    }
                } catch (_: Throwable) {
                    throw CameraControlException.TransportFailed
                }
            updateRoundTripMeasurement(force = true)
            nativeResult.throwIfControlCommandFailed()
        }
    }

    override suspend fun mfDrive(towardNear: Boolean, pulses: Int): MFDriveOutcome {
        cameraCommandMutex.withLock {
            if (_state.value !is CameraSessionState.Connected || !core.isAvailable) {
                return MFDriveOutcome.Refused(rawResponseCode = 0)
            }
            val raw =
                try {
                    withContext(Dispatchers.IO + NonCancellable) {
                        connectionOwner?.let { core.mfDrive(it, towardNear, pulses) } ?: -1
                    }
                } catch (_: Throwable) {
                    return MFDriveOutcome.Refused(rawResponseCode = 0)
                }
            updateRoundTripMeasurement(force = true)
            return when {
                raw == 0 -> MFDriveOutcome.Complete
                raw == 1 -> MFDriveOutcome.EndOfTravel
                raw == 2 -> MFDriveOutcome.StepTooSmall
                raw >= 0x10000 -> MFDriveOutcome.Refused(rawResponseCode = raw and 0xFFFF)
                else -> MFDriveOutcome.Refused(rawResponseCode = 0)
            }
        }
    }

    override suspend fun openCaptureInfo(sort: NikonOpenCaptureSort): NikonOpenCaptureInfo? {
        cameraCommandMutex.withLock {
            if (_state.value !is CameraSessionState.Connected || !core.isAvailable) return null
            val wire =
                try {
                    withContext(Dispatchers.IO + NonCancellable) {
                        connectionOwner?.let { core.openCaptureInfo(it, sort.rawValue) }
                    }
                } catch (_: Throwable) {
                    return null
                }
            return NikonOpenCaptureInfo.fromWire(wire)
        }
    }

    override suspend fun startOpenCapture(sort: NikonOpenCaptureSort): NikonOpenCaptureStart {
        cameraCommandMutex.withLock {
            if (_state.value !is CameraSessionState.Connected || !core.isAvailable) {
                throw NikonOpenCaptureRefusal(null)
            }
            val raw =
                try {
                    withContext(Dispatchers.IO + NonCancellable) {
                        connectionOwner?.let { core.startOpenCapture(it, sort.rawValue) } ?: -1L
                    }
                } catch (_: Throwable) {
                    throw NikonOpenCaptureRefusal(null)
                }
            return openCaptureStart(sort, raw)
        }
    }

    override suspend fun stopOpenCapture() {
        cameraCommandMutex.withLock {
            if (_state.value !is CameraSessionState.Connected || !core.isAvailable) {
                throw NikonOpenCaptureRefusal(null)
            }
            val raw =
                try {
                    withContext(Dispatchers.IO + NonCancellable) {
                        connectionOwner?.let(core::stopOpenCapture) ?: -1
                    }
                } catch (_: Throwable) {
                    throw NikonOpenCaptureRefusal(null)
                }
            when {
                raw == 0 -> Unit
                raw > 0 -> throw NikonOpenCaptureRefusal(raw)
                else -> throw NikonOpenCaptureRefusal(null)
            }
        }
    }

    override suspend fun seedInstantReviewBaseline() {
        if (_state.value !is CameraSessionState.Connected || !core.isAvailable) return
        val owner = connectionOwner ?: return
        withContext(Dispatchers.IO) { core.seedStillReviewBaseline(owner) }
    }

    override suspend fun resolveNewestStillHandle(): Int? {
        if (_state.value !is CameraSessionState.Connected || !core.isAvailable) return null
        val owner = connectionOwner ?: return null
        val handle = withContext(Dispatchers.IO) { core.resolveNewestStillHandle(owner) }
        return handle.takeIf { it != 0 }
    }

    override suspend fun stillThumbnail(handle: Int): ByteArray? {
        if (_state.value !is CameraSessionState.Connected || !core.isAvailable) return null
        val owner = connectionOwner ?: return null
        return withContext(Dispatchers.IO) { core.stillThumbnail(owner, handle) }
    }

    // The chunked fetch serializes per-transaction inside the native session,
    // interleaving with live-view frames; deliberately NOT under
    // cameraCommandMutex so control writes/polls aren't starved for its
    // multi-second duration.
    override suspend fun stillFullImage(handle: Int): ByteArray? {
        if (_state.value !is CameraSessionState.Connected || !core.isAvailable) return null
        val owner = connectionOwner ?: return null
        return withContext(Dispatchers.IO) { core.stillImage(owner, handle) }
    }

    override fun cancelStillImageFetch() {
        if (!core.isAvailable) return
        connectionOwner?.let(core::cancelStillImage)
    }

    override suspend fun setStillRating(handle: Int, stars: Int): Int? {
        if (_state.value !is CameraSessionState.Connected || !core.isAvailable) return null
        val owner = connectionOwner ?: return null
        val confirmed = withContext(Dispatchers.IO) { core.setObjectRating(owner, handle, stars) }
        return confirmed.takeIf { it >= 0 }
    }

    /** Shared gate for the still-release command family. */
    private suspend fun runStillCommand(command: (connectionOwner: Long) -> Int) {
        cameraCommandMutex.withLock {
            if (_state.value !is CameraSessionState.Connected) {
                throw CameraControlException.NotConnected
            }
            if (!core.isAvailable) {
                throw CameraControlException.CoreUnavailable
            }
            val nativeResult =
                try {
                    withContext(Dispatchers.IO + NonCancellable) {
                        connectionOwner?.let(command) ?: NikonNative.RECORDING_COMMAND_NO_SESSION
                    }
                } catch (_: Throwable) {
                    throw CameraControlException.TransportFailed
                }
            updateRoundTripMeasurement(force = true)
            when (nativeResult) {
                NikonNative.RECORDING_COMMAND_ACCEPTED -> Unit
                NikonNative.RECORDING_COMMAND_NO_SESSION ->
                    throw CameraControlException.NotConnected
                NikonNative.RECORDING_COMMAND_MEDIA_BUSY -> throw CameraControlException.MediaBusy
                NikonNative.RECORDING_COMMAND_REJECTED ->
                    throw CameraControlException.CommandRejected
                else -> throw CameraControlException.TransportFailed
            }
        }
    }

    /**
     * Sends at most the newest waiting AF coordinate. A command already inside
     * native I/O is allowed to finish, while every superseded waiter becomes a
     * no-op instead of replaying stale taps afterward.
     */
    override suspend fun changeAfArea(point: CameraFocusPoint): Boolean {
        return changeAfAreaAdmitted(point, null, touchFocusStyle)
    }

    override suspend fun changeAfArea(
        point: CameraFocusPoint, admission: CameraCommandAdmission,
    ): Boolean = changeAfAreaAdmitted(point, admission, touchFocusStyle)

    override suspend fun changeAfArea(point: CameraFocusPoint, style: TouchFocusStyle): Boolean =
        changeAfAreaAdmitted(point, null, style)

    private fun admits(admission: CameraCommandAdmission?): Boolean =
        admission == null || admission.admits(this)

    private suspend fun changeAfAreaAdmitted(
        point: CameraFocusPoint, admission: CameraCommandAdmission?, style: TouchFocusStyle,
    ): Boolean {
        if (!admits(admission)) throw CameraFocusException.CommandRejected
        val requestVersion = focusRequestVersion.incrementAndGet()
        return cameraCommandMutex.withLock {
            if (!admits(admission)) throw CameraFocusException.CommandRejected
            if (_state.value !is CameraSessionState.Connected) {
                throw CameraFocusException.NotConnected
            }
            if (!core.isAvailable) {
                throw CameraFocusException.CoreUnavailable
            }
            if (requestVersion != focusRequestVersion.get()) return@withLock false

            try {
                val nativeResult =
                    withContext(cameraCommandDispatcher + NonCancellable) {
                        if (!admits(admission)) throw CameraFocusException.CommandRejected
                        connectionOwner?.let { core.changeAfArea(it, point, style) }
                            ?: NikonNative.FOCUS_COMMAND_NO_SESSION
                    }
                updateRoundTripMeasurement(force = true)
                nativeResult.throwIfFocusCommandFailed()
                true
            } catch (error: CameraFocusException) {
                throw error
            } catch (_: Throwable) {
                throw CameraFocusException.TransportFailed
            }
        }
    }

    override fun setTouchFocusStyle(style: TouchFocusStyle) {
        touchFocusStyle = style
    }

    /** Runs the shared camera-authoritative recenter sequence on native I/O. */
    override suspend fun powerZoom(direction: PowerZoomDirection?, speed: Int) {
        cameraCommandMutex.withLock {
            if (_state.value !is CameraSessionState.Connected) {
                throw CameraFocusException.NotConnected
            }
            if (!core.isAvailable) {
                throw CameraFocusException.CoreUnavailable
            }
            try {
                val nativeResult =
                    withContext(cameraCommandDispatcher + NonCancellable) {
                        connectionOwner?.let {
                            core.powerZoom(it, direction?.parameter ?: 0, NikonPowerZoom.clampedSpeed(speed))
                        } ?: NikonNative.FOCUS_COMMAND_NO_SESSION
                    }
                updateRoundTripMeasurement(force = true)
                nativeResult.throwIfFocusCommandFailed()
            } catch (error: CameraFocusException) {
                throw error
            } catch (_: Throwable) {
                throw CameraFocusException.TransportFailed
            }
        }
    }

    override suspend fun resetFocusPoint() {
        focusRequestVersion.incrementAndGet()
        cameraCommandMutex.withLock {
            if (_state.value !is CameraSessionState.Connected) {
                throw CameraFocusException.NotConnected
            }
            if (!core.isAvailable) {
                throw CameraFocusException.CoreUnavailable
            }

            try {
                val nativeResult =
                    withContext(Dispatchers.IO + NonCancellable) {
                        connectionOwner?.let(core::resetFocusPoint)
                            ?: NikonNative.FOCUS_COMMAND_NO_SESSION
                    }
                updateRoundTripMeasurement(force = true)
                nativeResult.throwIfFocusCommandFailed()
            } catch (error: CameraFocusException) {
                throw error
            } catch (_: Throwable) {
                throw CameraFocusException.TransportFailed
            }
        }
    }

    override suspend fun disconnect() {
        connectionOwner?.let(core::requestActiveFocusRackStop)
        focusRequestVersion.incrementAndGet()
        // A manual refresh is not owned by either cancellable refresh job, so
        // clear state only after this mutex waits for any such JNI call. That
        // prevents its final readback from repopulating a disconnected session.
        stopPropertyRefresh(clearSnapshot = false)
        val connectionOwner = invalidateAttempt()
        withContext(NonCancellable) {
            cameraCommandMutex.withLock {
                try {
                    if (core.isAvailable && connectionOwner != null) {
                        withContext(Dispatchers.IO) { core.disconnect(connectionOwner) }
                    }
                } finally {
                    ignoreLiveRecordingStateUntilNanos = 0L
                    cameraRecordingEventVersion = 0L
                    _recordingState.value = CameraRecordingState.STANDBY
                    _reportedRecording.value = null
                    liveHeaderReportsRecording = true
                    _liveTimecode.value = null
                    _liveRemainingRecordTime.value = null
                    _cameraProperties.value = CameraPropertySnapshot()
                    _reportedCameraProperties.value = CameraPropertySnapshot()
                    _propertyRefreshStatus.value = CameraPropertyRefreshStatus.Idle
                    _latestCommandRoundTripMilliseconds.value = null
                    _state.value = CameraSessionState.Disconnected
                    _connectionProgress.value = CameraConnectionProgress()
                }
            }
        }
    }

    /**
     * A live-view header's record state, or `null` when the header does not carry it. An
     * unreported state changes nothing: it is not standby (OPENZCINE-IOS-1V).
     */
    private fun applyLiveHeaderRecordingState(recording: Boolean?) {
        if (_state.value !is CameraSessionState.Connected) return
        liveHeaderReportsRecording = recording != null
        if (recording != null) applyCameraRecordingState(recording)
    }

    /** Applies camera-authoritative record state from a live-view header or a record event. */
    private fun applyCameraRecordingState(recording: Boolean, force: Boolean = false) {
        if (_state.value !is CameraSessionState.Connected) return
        // Kept even while [recordingState] defers to an app command below: this report is what
        // confirms (or never confirms) that command.
        _reportedRecording.value = recording
        if (!force && System.nanoTime() < ignoreLiveRecordingStateUntilNanos) return
        _recordingState.value =
            if (recording) CameraRecordingState.RECORDING else CameraRecordingState.STANDBY
    }

    /** Publishes a live-view header's timecode while connected (A5-04); off reads as unknown. */
    private fun applyLiveTimecode(timecode: LiveFrameTimecode?) {
        if (_state.value !is CameraSessionState.Connected) return
        _liveTimecode.value = timecode?.running
    }

    /** Publishes the header's remaining record time in whole seconds while connected. */
    private fun applyLiveRemainingRecordTime(remaining: Duration?) {
        if (_state.value !is CameraSessionState.Connected) return
        _liveRemainingRecordTime.value = remaining?.inWholeSeconds?.seconds
    }

    /** Starts the native event drain after the current connection is established. */
    private fun startEventStream(attempt: Long) {
        val owner = connectionOwnerFor(attempt) ?: return
        try {
            core.startEventStream(
                owner,
                object : NikonNative.SessionEventListener {
                    override fun onEvent(
                        rawEventCode: Int,
                        transactionId: Long,
                        rawParameters: LongArray,
                    ) {
                        applyCameraEvent(attempt, rawEventCode, transactionId, rawParameters)
                    }

                    override fun onEnded(message: String?) {
                        if (message == null) return
                        if (usbTransport == null) {
                            reportEventChannelDegraded(attempt, message)
                        } else {
                            markTerminalEventChannelEnded(attempt, message)
                        }
                    }
                },
            )
        } catch (error: Throwable) {
            if (isCurrentAttempt(attempt)) {
                phaseLogger("eventChannelEnded", error.message ?: "Camera event channel failed.")
            }
        }
    }

    /**
     * Records a PTP-IP event-channel loss without dropping a still-healthy
     * command or live-view socket. PTP-IP owns those sockets independently,
     * matching the iOS session behavior; a later command or frame failure
     * remains responsible for recovery.
     */
    private fun reportEventChannelDegraded(attempt: Long, message: String) {
        if (!isCurrentAttempt(attempt)) return
        phaseLogger("eventChannelEnded", message)
        // iOS parity (`recoverFromEndedEventChannel`): a dead event drain has no re-open path,
        // and a session that stops answering the body's liveness probes gets CLOSED BY THE
        // BODY 30-120 s later as an unexplained drop. One clean reconnect now beats that.
        markLiveViewStreamExhausted()
    }

    /**
     * Live-view pump exhausted its restart budget (iOS stall escalate). Tear
     * down the active attempt so [MonitorSessionRecovery] can full-reconnect
     * instead of spinning a Connected session with a dead feed forever.
     */
    private fun markLiveViewStreamExhausted() {
        val attempt =
            synchronized(attemptLock) {
                if (_state.value !is CameraSessionState.Connected) return
                activeAttempt
            } ?: return
        markTerminalEventChannelEnded(
            attempt,
            "Live view stopped after repeated pump failures.",
        )
    }

    /**
     * Tears down a USB session after an interrupt-endpoint failure. USB events
     * share the claimed transport with commands, so this is terminal unlike a
     * PTP-IP event-socket failure.
     */
    private fun markTerminalEventChannelEnded(attempt: Long, message: String) {
        val connectionOwner =
            synchronized(attemptLock) {
                if (activeAttempt != attempt) return@synchronized null
                activeAttempt = null
                val owner = activeConnectionOwner
                activeConnectionOwner = null
                // Keep monitor recovery paused until teardown releases the
                // claimed USB transport. A reconnect before that point can
                // contend for the body while its previous PTP slot is live.
                _state.value = CameraSessionState.Connecting
                owner
            }
        if (connectionOwner == null) return
        ignoreLiveRecordingStateUntilNanos = 0L
        cameraRecordingEventVersion = 0L
        _recordingState.value = CameraRecordingState.STANDBY
        _reportedRecording.value = null
        liveHeaderReportsRecording = true
        _liveTimecode.value = null
        _liveRemainingRecordTime.value = null
        stopPropertyRefresh(clearSnapshot = true)
        _connectionProgress.value = CameraConnectionProgress(CameraConnectionPhase.FAILED, message)
        phaseLogger("eventChannelEnded", message)
        propertyRefreshScope.launch {
            try {
                // The native event reader marks itself inactive before this
                // callback, so this owned teardown cannot wait for its own
                // reader thread. Match normal disconnect ownership: wait for
                // any in-flight command, use IO for JNI, and only then allow
                // monitor recovery to begin another USB attempt.
                withContext(NonCancellable) {
                    cameraCommandMutex.withLock {
                        if (core.isAvailable) {
                            withContext(propertyRefreshDispatcher) {
                                core.disconnect(connectionOwner)
                            }
                        }
                    }
                }
            } catch (error: Throwable) {
                phaseLogger(
                    "eventChannelCleanupFailed",
                    error.message ?: "Camera event-channel cleanup failed.",
                )
            } finally {
                synchronized(attemptLock) {
                    if (activeAttempt == null && _state.value is CameraSessionState.Connecting) {
                        _state.value = CameraSessionState.Disconnected
                    }
                }
            }
        }
    }

    /** Maps only established event codes; all other camera data remains raw. */
    private fun applyCameraEvent(
        attempt: Long,
        rawEventCode: Int,
        transactionId: Long,
        rawParameters: LongArray,
    ) {
        if (!isCurrentAttempt(attempt) || _state.value !is CameraSessionState.Connected) return
        val code = rawEventCode and EVENT_CODE_MASK
        val parameters = rawParameters.map { it and UINT32_MASK }
        val event =
            when (code) {
                MOVIE_RECORD_STARTED ->
                    CameraSessionEvent.RecordingStarted(
                        code,
                        transactionId and UINT32_MASK,
                        parameters,
                    )
                MOVIE_RECORD_COMPLETE ->
                    CameraSessionEvent.RecordingStopped(
                        code,
                        transactionId and UINT32_MASK,
                        parameters,
                    )
                MOVIE_RECORD_INTERRUPTED ->
                    CameraSessionEvent.RecordingInterrupted(
                        code,
                        transactionId and UINT32_MASK,
                        parameters,
                        parameters.firstOrNull(),
                    )
                DEVICE_PROPERTY_CHANGED ->
                    CameraSessionEvent.PropertyChanged(
                        code,
                        transactionId and UINT32_MASK,
                        parameters,
                        parameters.firstOrNull(),
                    )
                // Nikon signals a body-fired still through the GetEventEx poll as ObjectAdded
                // and/or CaptureComplete; both drive the same shell sync (iOS routes both to one
                // handler). The MonitorScreen collector debounces the resulting burst.
                STILL_CAPTURE_COMPLETE, OBJECT_ADDED ->
                    CameraSessionEvent.StillCaptureCompleted(
                        code,
                        transactionId and UINT32_MASK,
                        parameters,
                    )
                else ->
                    CameraSessionEvent.Unknown(
                        code,
                        transactionId and UINT32_MASK,
                        parameters,
                    )
            }
        _events.tryEmit(event)

        when (event) {
            is CameraSessionEvent.RecordingStarted -> {
                cameraRecordingEventVersion += 1
                applyCameraRecordingState(recording = true, force = true)
            }
            is CameraSessionEvent.RecordingStopped -> {
                cameraRecordingEventVersion += 1
                applyCameraRecordingState(recording = false, force = true)
            }
            is CameraSessionEvent.RecordingInterrupted -> {
                cameraRecordingEventVersion += 1
                applyCameraRecordingState(recording = false, force = true)
            }
            is CameraSessionEvent.PropertyChanged -> {
                scheduleEventPropertyRefresh(attempt, event.propertyCode)
            }
            // The monitor shell owns the body-capture sync (instant playback +
            // shots refresh) off the shared event flow.
            is CameraSessionEvent.StillCaptureCompleted -> Unit
            is CameraSessionEvent.Unknown ->
                // A renamed custom Picture Control (`0xC10B`, p2 1 = video menu): re-read that
                // menu's item; Swift fetches the stored names again before it (#455).
                if (code == PICTURE_CONTROL_ADJUST_CHANGED) {
                    val video = parameters.getOrNull(1) == 1L
                    scheduleEventPropertyRefresh(
                        attempt,
                        if (video) MOVIE_ACTIVE_PICTURE_CONTROL else ACTIVE_PICTURE_CONTROL,
                    )
                }
        }
    }

    /** Starts one full property burst, then conservative round-robin reads. */
    private fun startPropertyRefresh(attempt: Long) {
        stopPropertyRefresh(clearSnapshot = false)
        _initialMonitorPropertiesReady.value = false
        _propertyRefreshStatus.value = CameraPropertyRefreshStatus.Refreshing
        val job =
            propertyRefreshScope.launch {
                // Full live-order burst (no 1.5 s gaps). The monitor holds live
                // view until [initialMonitorPropertiesReady] so this owns the
                // command channel without competing with GetLiveViewImageEx.
                try {
                    refreshCameraProperties(
                        attempt = attempt,
                        request = NikonNative.PROPERTY_REFRESH_BOOTSTRAP,
                        propertyCode = 0L,
                    )
                } finally {
                    // Always open the feed; even a degraded/partial bootstrap
                    // is better than an infinite loader.
                    if (ownsConnectedAttempt(attempt)) {
                        _initialMonitorPropertiesReady.value = true
                    }
                }
                var fastTick = 0
                var autoExposureFastTick = 0
                var selectorElapsedMillis = 0L
                var lastCaptureSelector = _cameraProperties.value.captureSelector
                var flipFastTicksRemaining = 0
                while (isActive && ownsConnectedAttempt(attempt)) {
                    // While the EV meter tool is visible (and not recording),
                    // the needle reads at its own fast cadence between the
                    // regular ticks; one full-cycle visit lags the meter by
                    // minutes. Every [EV_TICKS_PER_PROPERTY_POLL]th fast tick
                    // still runs the normal round-robin so nothing starves.
                    val evFast =
                        evIndicatorFastPolling &&
                            _recordingState.value != CameraRecordingState.RECORDING
                    if (evFast) {
                        delay(evIndicatorPollIntervalMillis.coerceAtLeast(1L))
                        if (!isActive || !ownsConnectedAttempt(attempt)) break
                        refreshCameraProperties(
                            attempt = attempt,
                            request = NikonNative.PROPERTY_REFRESH_EV_INDICATOR,
                            propertyCode = 0L,
                        )
                        fastTick += 1
                        if (fastTick % EV_TICKS_PER_PROPERTY_POLL != 0) continue
                    } else if (flipFastTicksRemaining > 0) {
                        // Photo↔video flip: the facade queued the new mode's
                        // value burst; a short fast-poll run drains it (and
                        // its follow-up descriptor pass) in ~1-2 s while
                        // frames keep interleaving, then the slow cadence
                        // resumes.
                        flipFastTicksRemaining -= 1
                        delay(MODE_FLIP_FAST_POLL_INTERVAL_MILLIS)
                    } else if (selectorPollIntervalMillis < propertyPollIntervalMillis) {
                        // The physical stills/movie lever only surfaces via a
                        // property read; the 3 s round-robin left the chrome ~6 s
                        // behind it. Sub-poll the selector alone at a sub-second gap
                        // BETWEEN heavy ticks so the chrome flips within ~1 s (iOS
                        // polls it off its frame loop) WITHOUT changing the heavy
                        // round-robin cadence; a heavy NEXT still lands once every
                        // propertyPollIntervalMillis.
                        delay(selectorPollIntervalMillis.coerceAtLeast(1L))
                        if (!isActive || !ownsConnectedAttempt(attempt)) break
                        // Auto-exposure shutter/ISO often change with no event
                        // (#268). Alternate those camera-owned reads with the
                        // selector on the same 750 ms lane so the feed still
                        // pays one PTP per tick. The core no-ops when M +
                        // manual ISO owns every exposure value.
                        val autoExposurePoll =
                            _cameraProperties.value.autoExposurePoll &&
                                _recordingState.value != CameraRecordingState.RECORDING
                        if (autoExposurePoll) {
                            autoExposureFastTick += 1
                        }
                        if (autoExposurePoll && autoExposureFastTick % 2 == 0) {
                            refreshCameraProperties(
                                attempt = attempt,
                                request = NikonNative.PROPERTY_REFRESH_AUTO_EXPOSURE,
                                propertyCode = 0L,
                            )
                        } else {
                            refreshCameraProperties(
                                attempt = attempt,
                                request = NikonNative.PROPERTY_REFRESH_SELECTOR,
                                propertyCode = 0L,
                            )
                        }
                        val fastSelector = _cameraProperties.value.captureSelector
                        if (fastSelector != lastCaptureSelector) {
                            lastCaptureSelector = fastSelector
                            flipFastTicksRemaining = MODE_FLIP_FAST_POLL_TICKS
                        }
                        selectorElapsedMillis += selectorPollIntervalMillis
                        if (selectorElapsedMillis < propertyPollIntervalMillis) continue
                        selectorElapsedMillis = 0L
                    } else {
                        delay(propertyPollIntervalMillis.coerceAtLeast(1L))
                    }
                    if (!isActive || !ownsConnectedAttempt(attempt)) break
                    refreshCameraProperties(
                        attempt = attempt,
                        request = NikonNative.PROPERTY_REFRESH_NEXT,
                        propertyCode = 0L,
                    )
                    val selector = _cameraProperties.value.captureSelector
                    if (selector != lastCaptureSelector) {
                        lastCaptureSelector = selector
                        flipFastTicksRemaining = MODE_FLIP_FAST_POLL_TICKS
                    }
                }
            }
        synchronized(propertyRefreshJobLock) {
            if (ownsConnectedAttempt(attempt)) {
                propertyPollingJob = job
            } else {
                job.cancel()
            }
        }
    }

    /**
     * Cancels polling and pending event work before connection teardown/retry. Every clearing
     * caller is an attempt of this session's own host failing or restarting, so the cleared
     * snapshot keeps the capture mode; [disconnect] empties it fully.
     */
    private fun stopPropertyRefresh(clearSnapshot: Boolean) {
        synchronized(propertyRefreshJobLock) {
            propertyPollingJob?.cancel()
            propertyPollingJob = null
            eventPropertyRefreshJob?.cancel()
            eventPropertyRefreshJob = null
            pendingEventPropertyCodes.clear()
        }
        if (clearSnapshot) {
            _cameraProperties.value = _cameraProperties.value.retainingCaptureMode()
            _reportedCameraProperties.value = CameraPropertySnapshot()
        }
        _propertyRefreshStatus.value = CameraPropertyRefreshStatus.Idle
        _initialMonitorPropertiesReady.value = false
    }

    /** Coalesces a burst of camera property events into a bounded delayed refresh. */
    private fun scheduleEventPropertyRefresh(attempt: Long, propertyCode: Long?) {
        val rawPropertyCode = guardPropertyCode(propertyCode) ?: return
        if (!ownsConnectedAttempt(attempt)) return
        synchronized(propertyRefreshJobLock) {
            if (!ownsConnectedAttempt(attempt)) return
            pendingEventPropertyCodes += rawPropertyCode
            startEventPropertyRefreshIfIdle(attempt)
        }
    }

    /**
     * Drains up to [MAX_EVENT_PROPERTY_REFRESHES] announcements after the debounce window, then
     * schedules another pass if the burst overflowed that cap.
     *
     * Never restarts a pass that is already pending. Cancel-and-reschedule made this a *resetting*
     * debounce: a body that keeps announcing, an operator turning an aperture ring, pushed the
     * read out for as long as the turn lasted, so the value on screen only caught up once the hand
     * stopped (#268). Overflow stays queued in [LinkedHashSet] announcement order instead of being
     * discarded; a dropped announcement leaves that readout stale until the ~20 s round-robin
     * reaches it. Callers hold [propertyRefreshJobLock].
     */
    private fun startEventPropertyRefreshIfIdle(attempt: Long) {
        if (eventPropertyRefreshJob?.isActive == true) return
        eventPropertyRefreshJob =
            propertyRefreshScope.launch {
                delay(propertyEventDebounceMillis.coerceAtLeast(1L))
                val propertyCodes =
                    synchronized(propertyRefreshJobLock) {
                        if (!ownsConnectedAttempt(attempt)) {
                            pendingEventPropertyCodes.clear()
                            emptyList()
                        } else {
                            pendingEventPropertyCodes
                                .take(MAX_EVENT_PROPERTY_REFRESHES)
                                .also { pendingEventPropertyCodes -= it }
                        }
                    }
                for (rawCode in propertyCodes) {
                    if (!isActive || !ownsConnectedAttempt(attempt)) break
                    refreshCameraProperties(
                        attempt = attempt,
                        request = NikonNative.PROPERTY_REFRESH_EVENT,
                        propertyCode = rawCode,
                    )
                }
                synchronized(propertyRefreshJobLock) {
                    eventPropertyRefreshJob = null
                    if (pendingEventPropertyCodes.isNotEmpty()) {
                        startEventPropertyRefreshIfIdle(attempt)
                    }
                }
            }
    }

    /** Rejects invalid raw-event values without inventing a property identifier. */
    private fun guardPropertyCode(propertyCode: Long?): Long? =
        propertyCode?.takeIf { it >= 0L && it <= UINT32_MASK }

    /**
     * Runs one native semantic readback at a time and never lets a failed
     * noncritical read overwrite last-known values or connection state.
     */
    private suspend fun refreshCameraProperties(
        attempt: Long,
        request: Int,
        propertyCode: Long,
    ) {
        propertyRefreshMutex.withLock {
            if (!ownsConnectedAttempt(attempt)) return
            if (!core.isAvailable) {
                _propertyRefreshStatus.value =
                    CameraPropertyRefreshStatus.Degraded(
                        CameraPropertyRefreshFailure.CORE_UNAVAILABLE,
                    )
                return
            }
            // Only bootstrap (and degraded recoveries) surface "Refreshing" in
            // the shell. Steady-state NEXT polls used to flip Refreshing→Ready
            // every interval and recompose monitor chrome on top of the feed hitch.
            val isBootstrap = request == NikonNative.PROPERTY_REFRESH_BOOTSTRAP
            if (isBootstrap) {
                _propertyRefreshStatus.value = CameraPropertyRefreshStatus.Refreshing
            }
            cameraCommandMutex.withLock {
                if (!ownsConnectedAttempt(attempt)) return
                val readback = readNativePropertySnapshot(request, propertyCode)
                updateRoundTripMeasurement()
                if (!ownsConnectedAttempt(attempt)) return
                if (
                    readback.isValid &&
                        readback.result != NativePropertyRefreshResult.NO_SESSION
                ) {
                    // Avoid rewriting an equal snapshot; property StateFlow
                    // collectors recompose the whole property bar otherwise.
                    val next = readback.snapshot
                    if (next != _reportedCameraProperties.value) {
                        _reportedCameraProperties.value = next
                    }
                    if (next != _cameraProperties.value) {
                        _cameraProperties.value = next
                    }
                }
                val nextStatus = readback.result.toRefreshStatus()
                if (
                    isBootstrap ||
                        nextStatus !is CameraPropertyRefreshStatus.Ready ||
                        _propertyRefreshStatus.value !is CameraPropertyRefreshStatus.Ready
                ) {
                    _propertyRefreshStatus.value = nextStatus
                }
            }
        }
    }

    /** Performs one blocking semantic readback and maps bridge failures to a typed result. */
    private suspend fun readNativePropertySnapshot(
        request: Int,
        propertyCode: Long,
    ): CameraPropertyRefreshWireResult {
        val owner = connectionOwner ?: return CameraPropertySnapshotWire.decode(null)
        val payload =
            try {
                withContext(propertyRefreshDispatcher) {
                    core.refreshPropertySnapshot(
                        connectionOwner = owner,
                        request = request,
                        recording = _recordingState.value == CameraRecordingState.RECORDING,
                        propertyCode = propertyCode,
                    )
                }
            } catch (error: CancellationException) {
                throw error
            } catch (_: Throwable) {
                null
            }
        return CameraPropertySnapshotWire.decode(payload)
    }

    /** Resolves a native non-terminal result to the public Android state model. */
    private fun NativePropertyRefreshResult.toRefreshStatus(): CameraPropertyRefreshStatus =
        when (this) {
            NativePropertyRefreshResult.ACCEPTED -> CameraPropertyRefreshStatus.Ready
            NativePropertyRefreshResult.NO_SESSION ->
                CameraPropertyRefreshStatus.Degraded(CameraPropertyRefreshFailure.NOT_CONNECTED)
            NativePropertyRefreshResult.MEDIA_BUSY ->
                CameraPropertyRefreshStatus.Degraded(CameraPropertyRefreshFailure.MEDIA_BUSY)
            NativePropertyRefreshResult.UNSUPPORTED ->
                CameraPropertyRefreshStatus.Degraded(
                    CameraPropertyRefreshFailure.UNSUPPORTED_PROPERTY,
                )
            NativePropertyRefreshResult.TRANSPORT_FAILED ->
                CameraPropertyRefreshStatus.Degraded(
                    CameraPropertyRefreshFailure.TRANSPORT_FAILED,
                )
        }

    private fun Int.throwIfRecordingCommandFailed() {
        when (this) {
            NikonNative.RECORDING_COMMAND_ACCEPTED -> Unit
            NikonNative.RECORDING_COMMAND_NO_SESSION -> throw CameraRecordingException.NotConnected
            NikonNative.RECORDING_COMMAND_MEDIA_BUSY -> throw CameraRecordingException.MediaBusy
            NikonNative.RECORDING_COMMAND_REJECTED -> throw CameraRecordingException.CommandRejected
            NikonNative.RECORDING_COMMAND_TRANSPORT_FAILED ->
                throw CameraRecordingException.TransportFailed
            else -> throw CameraRecordingException.TransportFailed
        }
    }

    private fun Int.throwIfControlCommandFailed() {
        when (this) {
            NikonNative.CONTROL_COMMAND_ACCEPTED -> Unit
            NikonNative.CONTROL_COMMAND_NO_SESSION -> throw CameraControlException.NotConnected
            NikonNative.CONTROL_COMMAND_MEDIA_BUSY -> throw CameraControlException.MediaBusy
            NikonNative.CONTROL_COMMAND_UNSUPPORTED -> throw CameraControlException.UnsupportedSelection
            NikonNative.CONTROL_COMMAND_REJECTED -> throw CameraControlException.CommandRejected
            NikonNative.CONTROL_COMMAND_READBACK_MISMATCH ->
                throw CameraControlException.ReadbackMismatch
            NikonNative.CONTROL_COMMAND_REFUSED_BUSY ->
                throw CameraControlException.Refused(ControlRefusal.CAMERA_BUSY)
            NikonNative.CONTROL_COMMAND_REFUSED_NOT_ALLOWED ->
                throw CameraControlException.Refused(ControlRefusal.NOT_ALLOWED_NOW)
            NikonNative.CONTROL_COMMAND_REFUSED_CONTROL_LOCKED ->
                throw CameraControlException.Refused(ControlRefusal.CONTROL_LOCKED)
            NikonNative.CONTROL_COMMAND_REFUSED_VALUE ->
                throw CameraControlException.Refused(ControlRefusal.VALUE_NOT_ACCEPTED)
            NikonNative.CONTROL_COMMAND_REFUSED_UNSUPPORTED ->
                throw CameraControlException.Refused(ControlRefusal.NOT_SUPPORTED)
            NikonNative.CONTROL_COMMAND_REFUSED_DIAL_OWNED ->
                throw CameraControlException.Refused(ControlRefusal.SET_ON_CAMERA_DIAL)
            NikonNative.CONTROL_COMMAND_TRANSPORT_FAILED ->
                throw CameraControlException.TransportFailed
            else -> throw CameraControlException.TransportFailed
        }
    }

    /**
     * Publishes the latest native command RTT into [latestCommandRoundTripMilliseconds].
     *
     * Live-view calls this every frame, so the default path is rate-limited to
     * avoid JNI + StateFlow churn. Explicit control / recording / focus commands
     * pass [force] so the operator-facing sample is never dropped behind a recent
     * frame sample (or the post-connect seed).
     */
    private fun updateRoundTripMeasurement(force: Boolean = false) {
        if (_state.value !is CameraSessionState.Connected) {
            _latestCommandRoundTripMilliseconds.value = null
            lastRoundTripPublishNanos = 0L
            return
        }
        val now = System.nanoTime()
        if (
            !force &&
                lastRoundTripPublishNanos != 0L &&
                now - lastRoundTripPublishNanos < ROUND_TRIP_PUBLISH_INTERVAL_NANOS
        ) {
            return
        }
        lastRoundTripPublishNanos = now
        _latestCommandRoundTripMilliseconds.value =
            connectionOwner?.let(core::latestRoundTripMilliseconds)
    }

    private fun Int.throwIfFocusCommandFailed() {
        when (this) {
            NikonNative.FOCUS_COMMAND_ACCEPTED -> Unit
            NikonNative.FOCUS_COMMAND_NO_SESSION -> throw CameraFocusException.NotConnected
            NikonNative.FOCUS_COMMAND_MEDIA_BUSY -> throw CameraFocusException.MediaBusy
            NikonNative.FOCUS_COMMAND_UNAVAILABLE -> throw CameraFocusException.Unavailable
            NikonNative.FOCUS_COMMAND_REJECTED -> throw CameraFocusException.CommandRejected
            NikonNative.FOCUS_COMMAND_TRANSPORT_FAILED ->
                throw CameraFocusException.TransportFailed
            else -> throw CameraFocusException.TransportFailed
        }
    }

    private companion object {
        val nextConnectionOwner = AtomicLong()
        const val RECORDING_READBACK_GRACE_NANOS: Long = 1_500_000_000L
        /**
         * Steady-state property poll gap. Live view and property reads share
         * one PTP `transactionLock`; 1.5 s left a visible hitch every ~30–45
         * frames. 3 s keeps battery/ISO fresh enough without punching the feed.
         */
        const val PROPERTY_POLL_INTERVAL_MILLIS: Long = 3_000L

        /**
         * Fast-poll cadence after a photo↔video flip while the facade drains
         * the new mode's queued value burst; frames interleave between ticks.
         */
        const val MODE_FLIP_FAST_POLL_INTERVAL_MILLIS: Long = 250L

        /**
         * Fast ticks per flip: chunk (8) × ticks comfortably covers the full
         * photo/video set plus the follow-up descriptor pass.
         */
        const val MODE_FLIP_FAST_POLL_TICKS: Int = 8
        /**
         * Fast EV-needle gap while the meter tool is visible. A single-byte
         * indicator read is the cheapest possible transaction, but it still
         * shares the live-view `transactionLock`; keep it well below the
         * feed's hitch-visibility threshold.
         */
        const val EV_INDICATOR_POLL_INTERVAL_MILLIS: Long = 750L
        /** Fast EV ticks per regular round-robin property poll (750 ms × 4 = 3 s). */
        const val EV_TICKS_PER_PROPERTY_POLL: Int = 4
        /**
         * Steady-state photo/video selector poll gap. The physical stills/movie
         * lever only surfaces via a property read; iOS detects it in ~0.5 s off
         * its frame loop, but the Android 3 s round-robin left the chrome ~6 s
         * behind. A single-byte selector read at this cadence flips the chrome
         * within ~1 s while the heavy set keeps its 3 s gap (the same trade the
         * EV needle already makes). [verify-on-HW]
         */
        const val SELECTOR_POLL_INTERVAL_MILLIS: Long = 750L
        /** A property write slower than this stalls the feed behind the transaction gate. */
        const val SLOW_WRITE_THRESHOLD_MILLIS: Long = 1_500L
        /**
         * Coalescing window before an announced-change burst is read back.
         *
         * A camera-announced change is the operator's own hand on the body, so this stays short:
         * 250 ms was long enough that a turned aperture ring visibly lagged the camera. The window
         * is non-resetting and the drain is capped, so a body that announces continuously still
         * costs one read per window rather than one per announcement; matching the every-other-
         * frame stride the iOS safe point uses while announcements are pending.
         */
        const val PROPERTY_EVENT_DEBOUNCE_MILLIS: Long = 100L
        /** Max rate for command RTT StateFlow updates (LV frames fire every present). */
        const val ROUND_TRIP_PUBLISH_INTERVAL_NANOS: Long = 250_000_000L
        /** Announcements re-read per drain; mirrors the core's `CameraAnnouncedPropertyQueue`. */
        const val MAX_EVENT_PROPERTY_REFRESHES: Int = 4
        const val EVENT_BUFFER_CAPACITY: Int = 64
        const val EVENT_CODE_MASK: Int = 0xFFFF
        const val UINT32_MASK: Long = 0xFFFF_FFFFL
        const val OBJECT_ADDED: Int = 0x4002
        const val DEVICE_PROPERTY_CHANGED: Int = 0x4006
        const val STILL_CAPTURE_COMPLETE: Int = 0x400D
        const val MOVIE_RECORD_INTERRUPTED: Int = 0xC105
        const val MOVIE_RECORD_COMPLETE: Int = 0xC108
        const val MOVIE_RECORD_STARTED: Int = 0xC10A
        const val PICTURE_CONTROL_ADJUST_CHANGED: Int = 0xC10B
        const val ACTIVE_PICTURE_CONTROL: Long = 0xD200L
        const val MOVIE_ACTIVE_PICTURE_CONTROL: Long = 0xD237L
        const val INITIATOR_GUID_BYTE_COUNT: Int = 16
    }

    private fun beginAttempt(): Long? {
        val attempt =
            synchronized(attemptLock) {
                if (_state.value !is CameraSessionState.Disconnected) return@synchronized null
                nextAttempt += 1
                activeAttempt = nextAttempt
                activeConnectionOwner = nextConnectionOwner.incrementAndGet()
                _state.value = CameraSessionState.Connecting
                _connectionProgress.value =
                    CameraConnectionProgress(CameraConnectionPhase.HANDSHAKING)
                nextAttempt
            }
        if (attempt != null) {
            stopPropertyRefresh(clearSnapshot = true)
            _latestCommandRoundTripMilliseconds.value = null
        }
        return attempt
    }

    private fun isCurrentAttempt(attempt: Long): Boolean =
        synchronized(attemptLock) { activeAttempt == attempt }

    /** Returns the native ownership token only while [attempt] is still current. */
    private fun connectionOwnerFor(attempt: Long): Long? =
        synchronized(attemptLock) {
            activeConnectionOwner?.takeIf { activeAttempt == attempt }
        }

    private fun connectedAttempt(): Long? =
        synchronized(attemptLock) {
            activeAttempt?.takeIf { _state.value is CameraSessionState.Connected }
        }

    private fun ownsConnectedAttempt(attempt: Long): Boolean =
        synchronized(attemptLock) {
            activeAttempt == attempt && _state.value is CameraSessionState.Connected
        }

    private fun updateAttempt(attempt: Long, state: CameraSessionState): Boolean =
        synchronized(attemptLock) {
            if (activeAttempt != attempt) return@synchronized false
            _state.value = state
            true
        }

    /**
     * Keeps a successful attempt current for its event stream, while releasing
     * a failed attempt so a new connection can begin immediately.
     */
    private fun clearCompletedConnectionAttempt(attempt: Long) {
        synchronized(attemptLock) {
            if (activeAttempt == attempt && _state.value !is CameraSessionState.Connected) {
                activeAttempt = null
                activeConnectionOwner = null
            }
        }
    }

    /** Invalidates the current attempt and returns its native teardown owner. */
    private fun invalidateAttempt(): Long? =
        synchronized(attemptLock) {
            val connectionOwner = activeConnectionOwner
            activeAttempt = null
            activeConnectionOwner = null
            _state.value = CameraSessionState.Disconnected
            _connectionProgress.value = CameraConnectionProgress()
            connectionOwner
        }

    private suspend fun cancelAttempt(attempt: Long) {
        val connectionOwner =
            synchronized(attemptLock) {
                if (activeAttempt != attempt) return@synchronized null
                val owner = activeConnectionOwner
                activeAttempt = null
                activeConnectionOwner = null
                _state.value = CameraSessionState.Disconnected
                _connectionProgress.value = CameraConnectionProgress()
                owner
            }
        if (connectionOwner != null) {
            stopPropertyRefresh(clearSnapshot = true)
        }
        if (connectionOwner != null && core.isAvailable) {
            withContext(NonCancellable) {
                cameraCommandMutex.withLock {
                    withContext(Dispatchers.IO) { core.disconnect(connectionOwner) }
                }
            }
        }
    }

    /** Publishes only stable facade phase names across the Kotlin/Swift boundary. */
    private fun publishNativeConnectionPhase(phase: String, detail: String) {
        val mapped =
            when (phase) {
                // The dial's body wake (`NikonBodyWake`): waiting for a dozing body to answer.
                "discovering" -> CameraConnectionPhase.DISCOVERING
                "handshaking" -> CameraConnectionPhase.HANDSHAKING
                "pairing" -> CameraConnectionPhase.PAIRING
                "confirmOnCamera" -> CameraConnectionPhase.CONFIRM_ON_CAMERA
                "connected" -> CameraConnectionPhase.CONNECTED
                "failed" -> CameraConnectionPhase.FAILED
                else -> null
            }
        if (mapped != null) {
            _connectionProgress.value = CameraConnectionProgress(mapped, detail)
        }
        phaseLogger(phase, detail)
    }
}

/**
 * Decodes the native `sessionStartOpenCapture` answer: shots in the low 32 bits and seconds above
 * on success, `-(0x10000 + code)` for a body refusal, other negatives for no answer.
 */
internal fun openCaptureStart(sort: NikonOpenCaptureSort, raw: Long): NikonOpenCaptureStart =
    when {
        raw >= 0L -> NikonOpenCaptureStart(sort, raw and 0xFFFF_FFFFL, raw ushr 32)
        raw <= -0x10000L -> throw NikonOpenCaptureRefusal((-raw - 0x10000L).toInt())
        else -> throw NikonOpenCaptureRefusal(null)
    }
