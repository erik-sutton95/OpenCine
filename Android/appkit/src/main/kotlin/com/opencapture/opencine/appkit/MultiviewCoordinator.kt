package com.opencapture.opencine.appkit

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.opencapture.opencine.core.CameraNetworkNote
import com.opencapture.opencine.core.MonitorEntryID
import com.opencapture.opencine.core.MonotonicInstant
import com.opencapture.opencine.core.MultiviewCameraPolicy
import com.opencapture.opencine.core.MultiviewLinkRefusal
import com.opencapture.opencine.core.MultiviewMemberLink
import com.opencapture.opencine.core.MultiviewRepairContext
import com.opencapture.opencine.core.MultiviewRepairResult
import com.opencapture.opencine.core.MultiviewRepairStep
import com.opencapture.opencine.core.MultiviewLinkStatus
import com.opencapture.opencine.core.NearbyCameraScanner
import com.opencapture.opencine.core.StationCameraRecord
import com.opencapture.opencine.core.StationCommission
import com.opencapture.opencine.core.StationCommissionOutcome
import com.opencapture.opencine.core.StationCommissioner
import com.opencapture.opencine.core.StationHostPath
import com.opencapture.opencine.core.StationNetwork
import com.opencapture.opencine.core.StationRestoreResult
import com.opencapture.opencine.core.StationSubnet
import com.opencapture.opencine.core.StationVerifyFinal
import com.opencapture.opencine.core.StreamID
import com.opencapture.opencine.multicam.EditorLease
import com.opencapture.opencine.multicam.EditorLeases
import com.opencapture.opencine.multicam.RecoveryBudget
import com.opencapture.opencine.multicam.ResourceAdmission
import com.opencapture.opencine.multicam.ResourceBudget
import com.opencapture.opencine.multicam.ResourceRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.UUID
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds

/**
 * What changed on a member that the app may need to follow (its borrowed editor, its own control
 * session). Swift twin: `MultiviewMemberChange`.
 */
public enum class MultiviewMemberChange {
    /** The member's camera was replaced or cleared. */
    CAMERA,

    /**
     * The member's control path changed: its control host, or it began connecting or restoring its
     * picture (a repair long enough to show; a shorter one changes nothing the operator uses).
     */
    CONTROL,

    /** The member was removed: the app clears what it shows for it. */
    REMOVED,
}

/**
 * What only the app has, as the coordinator and the shared screen ask for it. Every member has a
 * default, so an app adopts only what it offers and the interface grows without breaking an adopter.
 * The views the screen needs from the app are [MultiviewScreenHost]'s. Swift twin: `MultiviewHost`.
 */
public interface MultiviewHost {
    /** The operator's record confirmation preference (Settings): the stage asks before a record press when true. */
    public val confirmsRecord: Boolean get() = false

    /** Lends [slot]'s member to the app's Live View; false when it could not open. */
    public fun openLiveView(slot: Int): Boolean = false

    /** Ends any borrowed Live View; the members keep their links. */
    public fun closeLiveView() {}

    /** Closes the app's settings editors (their leases are already retired). */
    public fun closeEditors() {}

    /** A member's camera, control path or membership changed. */
    public fun memberChanged(slot: Int, change: MultiviewMemberChange) {}

    /** The app left (false) or returned to (true) the foreground. */
    public fun applicationActivityChanged(active: Boolean) {}

    /** The stage stopped: every member link is closed. */
    public fun stageStopped() {}

    /** Whether the app shows [slot]'s picture now; repairs wait while it does not. */
    public fun showsPicture(slot: Int): Boolean = true

    /** A diagnostic line (never a password). */
    public fun log(line: String) {}

    // The screen's half (Plan 4): what the shared screen asks of the app.

    /**
     * [slot]'s camera readings for its tile (names, format, storage, timecode, readouts, power,
     * whether a picture shows); null when the app has none, and the tile names its camera only.
     */
    public fun readings(slot: Int): MultiviewTileReadings? = null

    /** The app edits camera settings: the stage offers the CAMERA tool and its settings popup. */
    public val editsCameraSettings: Boolean get() = false

    /**
     * The app grades each member's picture with its Auto LUT: the stage offers the LUT tool and each
     * camera's Auto LUT option.
     */
    public val appliesAutoLUT: Boolean get() = false

    /**
     * The app's timecode jam (#454): the stage offers the TC tool, which opens its panel. Null (the
     * default) offers none.
     */
    public val timecodeJam: MultiviewTimecodeJam? get() = null

    /** [slot]'s member changed its Auto LUT choice ([MultiviewMember.lutEnabled]): apply it. */
    public fun lutChanged(slot: Int) {}

    /**
     * The app paints each member's picture in false color, calibrated to its recording tone: the
     * stage offers the FALSE tool.
     */
    public val rendersFalseColor: Boolean get() = false

    /** The stage's false color ([MultiviewStageState.falseColor]) changed: repaint every member. */
    public fun falseColorChanged() {}

    /**
     * The app reads live audio levels from its cameras ([MultiviewTileReadings.audio]): the stage
     * offers the AUDIO tool and a meter on each tile that has levels.
     */
    public val reportsAudioLevels: Boolean get() = false

    /**
     * Opens the app's settings editor on [slot], closing any other. The app opens the coordinator's
     * editor lease (`openEditorLease`) with it and asks `editorAdmits` before each change.
     */
    public fun openCameraSettings(slot: Int) {}

    /**
     * The open settings editor on [slot] as the popup shows it; null while none is open. The popup
     * opens the editor again only when the selected camera's controls become available
     * ([MultiviewCoordinator.controlsAvailable] turns true) while this is null, so the host returns
     * null once the editor it opened no longer reaches the camera: it drops the editor when the
     * member's camera or control path changes ([memberChanged] with CAMERA or CONTROL) or its own
     * link is replaced. An editor kept past that shows controls whose every change `editorAdmits`
     * refuses.
     */
    public fun cameraSettings(slot: Int): MultiviewCameraSettingsState? = null

    /**
     * What only the app knows about whether [slot] takes a settings change now (its own link is open,
     * no Live View borrows the member). [MultiviewCoordinator.controlsAvailable] asks it.
     */
    public fun admitsControls(slot: Int): Boolean = true

    /**
     * Steps the Add camera list shows under its footer: how a camera gets onto this phone's network
     * when the app cannot move it there itself (camera-menu steps, pairing). Null for none.
     */
    public val pickerGuidance: String? get() = null
}

/**
 * One slot's member as the coordinator owns it: its camera, its link's state on the stage, its
 * record state and its recovery budget. The link is the integration's; this is the stage's. Swift
 * twin: `MultiviewMember`.
 */
public class MultiviewMember<Camera>(
    /** The member's identity, kept through layout, selection and rotation. */
    public val id: UUID = UUID.randomUUID(),
    public val budget: RecoveryBudget = RecoveryBudget(2, 30.seconds),
) {
    /** The member's picture stream, named for the multicam engine. */
    public val stream: StreamID = StreamID()
    public val entryID: MonitorEntryID get() = MonitorEntryID(id)

    private var cameraState by mutableStateOf<Camera?>(null)
    public var camera: Camera?
        get() = cameraState
        set(value) {
            val old = cameraState
            cameraState = value
            val same = sameCamera
            if (same != null && !same(old, value)) onChange?.invoke(MultiviewMemberChange.CAMERA)
        }

    /** The identity the camera proved; null until it did. */
    public var identity: ByteArray? by mutableStateOf(null)

    /** Where the member was last opened; empty until then. */
    public var address: String by mutableStateOf("")
    public var status: String by mutableStateOf(MultiviewCopy.ADD_CAMERA)
    public var failureMessage: String? by mutableStateOf(null)

    private var connectingState by mutableStateOf(false)
    public var connecting: Boolean
        get() = connectingState
        set(value) {
            connectingState = value
            if (value) onChange?.invoke(MultiviewMemberChange.CONTROL)
        }

    private var recoveringState by mutableStateOf(false)

    /** A repair runs on the member's link. [restoring] is what the operator is told of it. */
    public var recovering: Boolean
        get() = recoveringState
        set(value) {
            recoveringState = value
            if (!value) {
                recoveringSince = null
                restoring = false
            }
        }

    private var restoringState by mutableStateOf(false)

    /**
     * The repair has run long enough to show: the tile says so, and its Live View and settings
     * wait. A lost packet is repaired in a fraction of a second and only blinks here.
     */
    public var restoring: Boolean
        get() = restoringState
        set(value) {
            val old = restoringState
            restoringState = value
            if (value && !old) onChange?.invoke(MultiviewMemberChange.CONTROL)
        }

    private var controlHostState by mutableStateOf<String?>(null)

    /** The host the member is controlled through, once its link reported `CONTROLLING`. */
    public var controlHost: String?
        get() = controlHostState
        set(value) {
            val old = controlHostState
            controlHostState = value
            if (old != value) onChange?.invoke(MultiviewMemberChange.CONTROL)
        }
    public var networkVerified: Boolean by mutableStateOf(false)

    /** Joined through the experimental shared Wi-Fi path. */
    public var experimental: Boolean by mutableStateOf(false)

    /** The link publishes a picture: from a started preview until the next open, a failed Reconnect or Remove. */
    public var publishing: Boolean by mutableStateOf(false)

    /** A record command on this member waits for its confirmation. */
    public var recordingBusy: Boolean by mutableStateOf(false)

    /** The camera's record state is fresh enough to plan a record press with. */
    public var recordingAvailable: Boolean by mutableStateOf(false)
    public var recordingNote: String? by mutableStateOf(null)
    public var lutEnabled: Boolean by mutableStateOf(true)

    /** When (coordinator clock, milliseconds) this phone lost the shared network while the member published. */
    public var pathLostAtMillis: Long? = null

    internal var onChange: ((MultiviewMemberChange) -> Unit)? = null
    internal var sameCamera: ((Camera?, Camera?) -> Boolean)? = null
    internal var repairJob: Job? = null
    internal var recoveringSince: MonotonicInstant? = null

    /** The removed camera's id and last address, offered back only when that camera is added again. */
    internal var removedAddress: Pair<String, String>? = null
}

/** Where the stage journal lives (the app's preferences). Swift twin: `MultiviewJournalStorage`. */
public class MultiviewJournalStorage(
    public val load: () -> MultiviewStageJournal.Stage?,
    /** Null deletes it. False when it was not written. */
    public val save: (MultiviewStageJournal.Stage?) -> Boolean,
)

/** The app's saved shared networks. Swift twin: `MultiviewNetworkStorage`. */
public class MultiviewNetworkStorage(
    /** The saved password for a network, null when none is saved. */
    public val password: (ssid: String, hotspot: Boolean) -> String?,
    public val save: (StationNetwork) -> Unit,
)

/** The coordinator's operator copy, the same in every app. Swift twin: `MultiviewCopy`. */
public object MultiviewCopy {
    public const val ADD_CAMERA: String = "Add camera"
    public const val APPROVE_ON_CAMERA: String = "Connecting · approve on camera"
    public const val CONNECTING_PREVIEW: String = "Connecting normal preview"
    public const val WAITING_FOR_VIDEO: String = "Waiting for video"
    public const val LIVE: String = "Live · Video mode"
    public const val RECONNECTING: String = "Reconnecting…"
    public const val COULD_NOT_CONNECT: String = "Could not connect"
    public const val COULD_NOT_CONNECT_PREVIEW: String = "Could not connect preview"
    public const val COULD_NOT_RESTORE: String = "Could not restore preview. Tap Reconnect to try again."
    public const val SHARED_NETWORK_LOST: String = "Shared network unavailable. Rejoin it, then reconnect this camera."
    public const val NOT_FOUND: String =
        "Could not find this camera on the shared Wi-Fi. Check that both devices use the same network and that client isolation is off, then tap Reconnect."
    public const val UNAVAILABLE_ADDRESS: String =
        "Camera discovery returned an unavailable address. Tap Reconnect to search again."
    public const val UNSUPPORTED_SUBNET: String =
        "Automatic discovery needs a shared IPv4 network with at most 1,022 device addresses."
    public const val DUPLICATE: String = "This camera is already in Multiview."
    public const val VERIFIED_WITHOUT_PREVIEW: String = "Wi-Fi join verified · Preview not supported yet"
    public const val NOT_QUALIFIED: String = "Multiview preview is not available for this camera model yet."
    public const val JOIN_NETWORK_FIRST: String = "Join the shared Wi-Fi network on this device first."
    public const val NOT_NEARBY: String = "Camera is not nearby. Check that it is powered on."
    public const val CHECK_NETWORK: String = "Check the network name and password."
    public const val CLEANUP_NOT_SAVED: String = "Could not save camera Wi-Fi cleanup. Try again."
    public const val SCAN_CLEANUP_FAILED: String =
        "Camera Wi-Fi could not be restored. Keep it powered on and close Multiview to retry."
    public const val CLOSE_CLEANUP_FAILED: String =
        "Some cameras could not return to their own Wi-Fi. Keep them powered on and close Multiview again to retry."

    public const val RECONNECT_LAST: String = "Reconnect last cameras"

    /** Reconnect last cameras' value: how many remembered cameras it would open now. */
    public fun lastCamerasFound(count: Int): String = if (count == 1) "1 camera found" else "$count cameras found"

    /** The search line while the stage looks for a member on the shared network. */
    public fun finding(attempt: Int, of: Int): String = "Finding camera on Wi-Fi · $attempt of $of"

    /** The search line for a camera that accepted the network: how long the stage keeps looking. */
    public fun finding(secondsLeft: Long): String = "Finding camera on Wi-Fi · $secondsLeft s left"

    /**
     * The Add camera list's footer: cameras the app moves onto [network] (approved on the camera where
     * [asksApproval]), or cameras already there (this phone's network when it has no name).
     */
    public fun pickerFooter(network: String, commissioned: Boolean, asksApproval: Boolean = true): String =
        when {
            commissioned -> "Each camera will join $network." + if (asksApproval) " Approve on the camera if asked." else ""
            network.isEmpty() -> "Cameras on this phone\u2019s network appear here."
            else -> "Cameras already on $network appear here."
        }

    /** A listed camera that joins without its picture. */
    public const val PREVIEW_UNAVAILABLE: String = "Try experimental shared Wi-Fi · Preview unavailable"
    public const val RECONNECT_BEFORE_SETTINGS: String = "Reconnect this camera before changing settings."
    public const val WAITING_FOR_CONTROLS: String = "Waiting for camera controls\u2026"
    public const val CONTROLS_UNAVAILABLE: String = "Controls unavailable"
    public const val LOCKED_WHILE_RECORDING: String = "Locked while recording"
    public const val CAMERA_SETTINGS: String = "Camera settings"
}

/** Why a coordinator step failed, with its operator copy. Swift twin: `MultiviewStageFailure`. */
public sealed class MultiviewStageFailure(message: String) : Exception(message) {
    /** This phone is not on the shared network. */
    public class Network : MultiviewStageFailure(MultiviewCopy.JOIN_NETWORK_FIRST)

    /** No nearby camera to use. */
    public class Unavailable : MultiviewStageFailure(MultiviewCopy.NOT_NEARBY)

    /** Another member already holds the camera that answered. Final: the search stops. */
    public class Duplicate : MultiviewStageFailure(MultiviewCopy.DUPLICATE)
    public class Message(text: String) : MultiviewStageFailure(text)
}

/** The stage stopped under a step (Swift: `CancellationError`); the step ends without copy. */
private class StageStopped : Exception("Multiview stage stopped")

/**
 * A member link's own refusal ([MultiviewLinkRefusal]) as the add or reconnect that met it ends: its
 * copy goes on the tile. Swift twin: `MultiviewLinkRefused`.
 */
private class MultiviewLinkRefused(message: String) : Exception(message)

/**
 * The Bluetooth turns of member repairs: one holder at a time, in request order, never while an
 * add commissions a camera or a network scan uses the radio.
 */
internal class MultiviewBluetoothQueue {
    private val waiters = ArrayDeque<CompletableDeferred<Boolean>>()
    private var held = false

    /** The waiter just granted a turn, until it takes it. */
    private var granting: CompletableDeferred<Boolean>? = null

    /** Adds and scans use Bluetooth now. */
    var othersUsing: () -> Boolean = { false }

    /** The stage still runs. */
    var open: () -> Boolean = { true }

    suspend fun turn(): (() -> Unit)? {
        if (!open()) return null
        if (!held && waiters.isEmpty() && !othersUsing()) {
            held = true
            return release()
        }
        val waiter = CompletableDeferred<Boolean>()
        waiters.addLast(waiter)
        val granted = try {
            waiter.await()
        } catch (e: CancellationException) {
            waiters.remove(waiter)
            // Granted while the caller was cancelled: hand the turn on.
            if (granting === waiter) {
                granting = null
                held = false
                pump()
            }
            throw e
        }
        if (granting === waiter) granting = null
        return if (granted) release() else null
    }

    /** Grants the next turn when Bluetooth is free. */
    fun pump() {
        if (waiters.isEmpty()) return
        if (!open()) {
            stop()
            return
        }
        if (held || othersUsing()) return
        held = true
        val next = waiters.removeFirst()
        granting = next
        next.complete(true)
    }

    /** Answers every waiter with no turn (the stage stopped). */
    fun stop() {
        val pending = waiters.toList()
        waiters.clear()
        for (waiter in pending) waiter.complete(false)
    }

    private fun release(): () -> Unit {
        var released = false
        return {
            if (!released) {
                released = true
                held = false
                pump()
            }
        }
    }
}

/**
 * One Multiview stage: up to `links.size` cameras on one shared network, each through its own
 * member link, with the rules every app shares (the reference Multiview session's rules). It
 * drives cameras only through the Core seams; what only the app has arrives through [host].
 * Main-thread confined: [scope] runs on the app's main dispatcher. Swift twin: `MultiviewCoordinator`.
 *
 * @param links one member link per slot, for the stage's lifetime.
 * @param members the members, when the app's link objects present their state; else new ones.
 * @param commissioner moves a nearby camera onto the network; null when cameras join only from
 *   their own menus (the camera is then opened at its sighting and its proof is kept).
 * @param scanner nearby discovery for the Add list; null when the integration has none.
 * @param describe the camera's journal record (its id is the camera's identity on the stage).
 * @param budget the app's qualification (default: one entry per link).
 * @param sightingAddress the address an integration that does not discover by probe saw the camera at.
 * @param failureMessage the operator copy for a failed add (default: the error's message).
 * @param probeWidth probes per batch while searching the subnet.
 * @param networkPath which of this phone's networks the stage watches (the chosen one by default).
 * @param clock the coordinator's clock in milliseconds (record report freshness, path loss, grace):
 *   the clock the links stamp [MultiviewRecordReport.receivedAtMillis] on, so it has no default.
 * @param monotonic the host clock the sessions stamp on (record plans, recovery budgets).
 */
public class MultiviewCoordinator<Camera, Link : MultiviewMemberLink<Camera>>(
    public val links: List<Link>,
    members: List<MultiviewMember<Camera>>? = null,
    internal val policy: MultiviewCameraPolicy<Camera>,
    internal val commissioner: StationCommissioner<Camera>?,
    private val scanner: NearbyCameraScanner<Camera>?,
    public val hostPath: StationHostPath,
    internal val describe: (Camera) -> StationCameraRecord,
    private val journal: MultiviewJournalStorage,
    private val networks: MultiviewNetworkStorage,
    scope: CoroutineScope,
    budget: ResourceBudget? = null,
    private val sightingAddress: ((Camera) -> String?)? = null,
    failureMessage: ((Throwable) -> String)? = null,
    probeWidth: Int = 64,
    internal val clock: () -> Long,
    internal val monotonic: () -> MonotonicInstant = { MonotonicInstant.now() },
    public val networkPath: MultiviewNetworkPath = MultiviewNetworkPath.CHOSEN,
) {
    public val members: List<MultiviewMember<Camera>> = members ?: links.map { MultiviewMember() }
    public var host: MultiviewHost? = null

    /** Layout, selection and Fit/Fill. */
    public val presentation: MultiviewStageState = MultiviewStageState(links.size)

    /**
     * Nearby cameras the Add list offers, as the scanner reported them. Where the scanner names a
     * [NearbyCameraScanner.sightingLifetimeMillis], a camera it stops reporting leaves the list.
     */
    public var found: List<Camera> by mutableStateOf(emptyList())

    /**
     * The cameras on the stage when it last had any (this stage's journal, or an earlier stage's),
     * in slot order: what Reconnect last cameras opens again.
     */
    public var rememberedCameras: List<MultiviewStageJournal.Camera> by mutableStateOf(emptyList())
        private set

    /** A network scan holds Bluetooth. */
    public var busy: Boolean by mutableStateOf(false)

    /** This phone is on the shared network. */
    public var ready: Boolean by mutableStateOf(false)
    public var ssid: String by mutableStateOf("")
    public var usePhoneHotspot: Boolean by mutableStateOf(false)
    public var password: String by mutableStateOf("")

    /** This phone's address on the joined Wi-Fi. */
    public var hostAddress: String by mutableStateOf("")
    public var networkConfigured: Boolean by mutableStateOf(false)
    public var configuringNetwork: Boolean by mutableStateOf(false)
    public var networkSetupError: String? by mutableStateOf(null)
    public var error: String? by mutableStateOf(null)
    public var closing: Boolean by mutableStateOf(false)
    public var groupRecordingBusy: Boolean by mutableStateOf(false)
    public var groupRecordingNote: String? by mutableStateOf(null)
    private var activeState by mutableStateOf(true)
    public val applicationActive: Boolean get() = activeState
    public var running: Boolean by mutableStateOf(false)
        private set

    /** Settings-editor leases: one per open editor, asked before every setting change. */
    public val editorLeases: EditorLeases = EditorLeases()

    /** A link can repair in place. Replacing the camera in the borrowed slot ends its presentation. */
    internal var liveViewLease: SessionLease<LiveViewEndpoint>? by mutableStateOf(null)
        private set
    // Reserve the member while the host decides. Only an accepted loan reaches the screen.
    private var openingLiveView: SessionLease<LiveViewEndpoint>? = null
    private val borrowedLiveView: SessionLease<LiveViewEndpoint>? get() = liveViewLease ?: openingLiveView

    internal var pendingReset: List<MultiviewStageJournal.Camera> by mutableStateOf(emptyList())

    private val tasks = CoroutineScope(scope.coroutineContext + SupervisorJob(scope.coroutineContext[Job]))
    private val resourceBudget = budget ?: ResourceBudget(links.size)
    private val failureText: (Throwable) -> String = failureMessage ?: { it.message ?: it.toString() }
    private val probeWidth = probeWidth.coerceAtLeast(1)
    internal val bluetooth = MultiviewBluetoothQueue()

    private var activityGeneration = 0
    private var foregroundAtMillis = Long.MIN_VALUE / 2

    /** The slot's one connection: an add, a Reconnect or a search for its camera. */
    private val connectionJobs = mutableMapOf<Int, Job>()

    /** Cancelled repairs that still unwind: the slot's next connection waits for its own. */
    private val endingRepairs = mutableMapOf<Int, Job>()
    private var hostJoin: Deferred<Unit>? = null
    private val addressReservations = mutableMapOf<String, UUID>()
    private val stationResetTasks = mutableMapOf<String, Deferred<StationRestoreResult>>()
    private val deferredReturns = mutableMapOf<String, String>()
    private var cleanupJournalWritten = false
    private var scanJob: Job? = null
    private var scanGeneration = 0

    /** When the scanner last reported each found camera (by its stage id), on [clock]. */
    private val sightedAt = mutableMapOf<String, Long>()
    private var networkScanJob: Deferred<Unit>? = null
    private var discovering = false
    private var monitor: Job? = null

    init {
        require(this.members.size == links.size && links.isNotEmpty())
        for (slot in links.indices) {
            val member = this.members[slot]
            links[slot].onStatus = { status -> show(status, slot) }
            member.sameCamera = { old, new -> old?.let { describe(it).id } == new?.let { describe(it).id } }
            member.onChange = { change ->
                if (change == MultiviewMemberChange.CAMERA) returnLiveView(slot)
                host?.memberChanged(slot, change)
            }
        }
        bluetooth.othersUsing = { busy || connectingCameras }
        bluetooth.open = { running }
    }

    // State

    public val connectingCameras: Boolean get() = members.any { it.connecting }
    internal val assigned: Boolean get() = members.any { it.camera != null }

    /** Cleanup is left from an earlier close: the stage is closed and cameras still need to go back to their own Wi-Fi. */
    public val hasPendingCleanup: Boolean get() = !running && pendingReset.isNotEmpty() && !closing
    public val stationNetwork: StationNetwork get() = StationNetwork(ssid, password, usePhoneHotspot)

    /**
     * The coordinator's half of a member link's status: the member's copy, and the control host it
     * records once the link's control path is up at the address it was opened at.
     */
    public fun show(status: MultiviewLinkStatus, slot: Int) {
        val member = members[slot]
        when (status) {
            MultiviewLinkStatus.OPENING -> member.status = MultiviewCopy.CONNECTING_PREVIEW
            MultiviewLinkStatus.CONTROLLING -> {
                member.controlHost = member.address
                member.failureMessage = null
            }
            MultiviewLinkStatus.AWAITING_PICTURE -> member.status = MultiviewCopy.WAITING_FOR_VIDEO
            MultiviewLinkStatus.LIVE -> if (member.status != MultiviewCopy.LIVE) member.status = MultiviewCopy.LIVE
            MultiviewLinkStatus.RECONNECTING -> member.status = MultiviewCopy.RECONNECTING
        }
    }

    internal fun sameCamera(a: Camera, b: Camera): Boolean = describe(a).id == describe(b).id

    /**
     * Whether the stage watches this phone's hotspot now ([networkPath]): the chosen source, or,
     * under [MultiviewNetworkPath.EITHER], the hotspot while this phone has no Wi-Fi address and
     * hosts one.
     */
    internal val watchesHotspot: Boolean
        get() = when (networkPath) {
            MultiviewNetworkPath.CHOSEN -> usePhoneHotspot
            MultiviewNetworkPath.EITHER -> hostPath.address(false) == null && hostPath.address(true) != null
        }

    /** This phone's address on the network the stage watches; null when it is not on it. */
    internal fun pathAddress(): String? = hostPath.address(watchesHotspot)

    /**
     * Saves the stage's network for the next stage; a network without a name (this phone's own, on
     * a stage without a commissioner) is not one to save.
     */
    private fun saveNetwork() {
        if (ssid.isEmpty()) return
        networks.save(stationNetwork)
    }

    // Lifecycle

    /**
     * Opens the stage: asks for a network (where a commissioner moves cameras onto it; without one
     * the cameras already share this phone's network), starts with empty slots, takes presentation
     * and cleanup from the journal, and runs the 1 s monitor.
     */
    public fun start() {
        if (running) return
        running = true
        hostAddress = ""
        ready = false
        networkConfigured = commissioner == null
        ssid = ""
        password = ""
        usePhoneHotspot = false
        restoreStage()
        scan()
        monitor = tasks.launch {
            while (isActive) {
                delay(1.seconds)
                tick()
            }
        }
    }

    /** Stops every link, task and scan. The journal keeps what close needs. */
    public fun stop() {
        closeEditors()
        persistStage()
        hostJoin?.cancel()
        hostJoin = null
        for (job in connectionJobs.values) job.cancel()
        connectionJobs.clear()
        commissioner?.closeCommissions()
        closeLiveView()
        running = false
        setApplicationActive(true)
        monitor?.cancel()
        stopDiscovery()
        networkScanJob?.cancel()
        ready = false
        password = ""
        for (slot in links.indices) {
            members[slot].repairJob?.cancel()
            links[slot].close()
        }
        bluetooth.stop()
        host?.stageStopped()
    }

    internal suspend fun tick() {
        if (networkPath == MultiviewNetworkPath.EITHER) {
            val hotspot = watchesHotspot
            if (usePhoneHotspot != hotspot) usePhoneHotspot = hotspot
        }
        ready = pathAddress() != null
        ageSightings()
        for (slot in links.indices) {
            contained("keepalive") { links[slot].keepalive() }
            val member = members[slot]
            val fresh = links[slot].recordReport?.let { clock() - it.receivedAtMillis < 3_000 } == true
            val available = member.controlHost != null && fresh
            if (member.recordingAvailable != available) member.recordingAvailable = available
            val since = member.recoveringSince
            if (!member.restoring && since != null && monotonic() - since >= RESTORE_NOTICE) member.restoring = true
            repairTick(slot)
        }
    }

    /**
     * Runs one of a link's or scanner's steps (Kotlin seams can throw; Swift's cannot): anything
     * but this coroutine's own cancellation is logged and comes back as null, so one member's
     * failure never ends the monitor or the app.
     */
    private suspend inline fun <T> contained(step: String, block: () -> T): T? = try {
        block()
    } catch (e: CancellationException) {
        currentCoroutineContext().ensureActive()
        host?.log("multiview: $step ended ${e.javaClass.simpleName}")
        null
    } catch (e: Exception) {
        host?.log("multiview: $step failed ${e.javaClass.simpleName}")
        null
    }

    // Nearby discovery

    /** What the cameras found nearby need from the shared network, one line per kind of camera. */
    public val networkNotes: List<CameraNetworkNote> get() = found.mapNotNull(policy::networkNote).distinct()

    private val discoveryNeeded: Boolean
        get() = needsDiscovery(
            running && !closing, applicationActive, members.any { it.camera == null }, connectingCameras,
        )

    /** Starts (or restarts) nearby discovery when something needs it, else stops it. */
    public fun scan() {
        scanJob?.cancel()
        val scanner = scanner
        if (!discoveryNeeded || scanner == null) {
            stopDiscovery()
            return
        }
        discovering = true
        scanGeneration += 1
        val generation = scanGeneration
        scanJob = tasks.launch {
            if (!scanner.waitUntilReady()) return@launch
            ensureActive()
            found = emptyList()
            sightedAt.clear()
            val scanned = contained("scan") {
                scanner.scan { camera ->
                    if (scanGeneration == generation) {
                        sightedAt[describe(camera).id] = clock()
                        val index = found.indexOfFirst { sameCamera(it, camera) }
                        if (index < 0) {
                            found = found + camera
                        } else if (scanner.sightingLifetimeMillis != null && found[index] != camera) {
                            // A scanner that repeats its sightings keeps its latest report (a saved
                            // setup a pass now sees); one that reports a camera once keeps its first.
                            found = found.toMutableList().also { it[index] = camera }
                        }
                    }
                }
            }
            // A scanner that failed is no longer discovering; the next demand starts it again.
            if (scanned == null && scanGeneration == generation) discovering = false
        }
    }

    /**
     * Drops found cameras the scanner has not reported for its lifetime: a camera that went quiet is
     * not offered for a tap that would end in "not found". A scanner without a lifetime keeps its
     * cameras until the scan restarts.
     */
    internal fun ageSightings() {
        val lifetime = scanner?.sightingLifetimeMillis ?: return
        if (found.isEmpty()) return
        val now = clock()
        val quiet = found.filter { camera -> sightedAt[describe(camera).id]?.let { now - it > lifetime } ?: true }
        if (quiet.isEmpty()) return
        val ids = quiet.map { describe(it).id }.toSet()
        found = found.filterNot { describe(it).id in ids }
        for (id in ids) sightedAt.remove(id)
    }

    private fun stopDiscovery() {
        scanJob?.cancel()
        scanGeneration += 1
        scanner?.stop()
        discovering = false
    }

    /**
     * Follows demand without restarting a running scan (that clears [found]) or starting one while
     * a network scan owns the radio.
     */
    internal fun refreshDiscovery() {
        if (!discoveryNeeded) {
            if (discovering) stopDiscovery()
        } else if (!discovering && !busy) {
            scan()
        }
    }

    // Network

    /**
     * The setup wizard's scan through a nearby camera; its cleanup is journaled before the camera
     * leaves its access point.
     */
    public suspend fun scanNetworks(onFound: (String) -> Unit) {
        val commissioner = commissioner
        if (!running || closing || busy || assigned || commissioner == null) throw CancellationException("no scan")
        busy = true
        val job = tasks.async {
            var camera: Camera? = null
            for (attempt in 0 until 10) {
                ensureActive()
                camera = found.firstOrNull { policy.hasPreview(it) }
                if (camera != null) break
                delay(300.milliseconds)
            }
            val chosen = camera ?: throw MultiviewStageFailure.Unavailable()
            stopDiscovery()
            val id = describe(chosen).id
            commissioner.scanNetworks(
                chosen,
                beforeStationChange = {
                    if (!recordStationChange(chosen)) throw MultiviewStageFailure.Message(MultiviewCopy.CLEANUP_NOT_SAVED)
                },
                onRestored = { restored ->
                    if (restored) {
                        pendingReset = pendingReset.filter { it.id != id }
                        if (pendingReset.isEmpty()) networkSetupError = null
                        persistStage()
                    } else {
                        networkSetupError = MultiviewCopy.SCAN_CLEANUP_FAILED
                    }
                },
                onFound = onFound,
            )
        }
        networkScanJob = job
        try {
            job.await()
        } catch (e: CancellationException) {
            job.cancel()
            throw e
        } finally {
            busy = false
            networkScanJob = null
            refreshDiscovery()
            bluetooth.pump()
        }
    }

    /** Journals [camera] for cleanup before it leaves its own access point. */
    public fun recordStationChange(camera: Camera): Boolean {
        val record = describe(camera)
        val saved = MultiviewStageJournal.Camera(
            slot = 0, id = record.id, name = record.name, modelId = record.modelId, identity = null,
            deviceAddress = record.deviceAddress, address = "", experimental = false, lutEnabled = false,
        )
        pendingReset = MultiviewStageJournal.cleanupTargets(pendingReset, listOf(saved))
        return persistStage()
    }

    public fun selectNetworkSource(hotspot: Boolean) {
        if (configuringNetwork || assigned) return
        usePhoneHotspot = hotspot
        ssid = ""
        password = ""
        invalidateNetworkConfirmation()
    }

    public fun selectNetwork(name: String) {
        if (configuringNetwork || assigned) return
        if (ssid != name) {
            ssid = name
            password = networks.password(name, usePhoneHotspot) ?: ""
        }
        invalidateNetworkConfirmation()
    }

    private fun invalidateNetworkConfirmation() {
        networkConfigured = false
        networkSetupError = null
        hostAddress = ""
        ready = false
    }

    /** Joins this phone to the chosen Wi-Fi (never to its own hotspot); one join at a time. */
    public suspend fun joinSharedNetwork() {
        hostJoin?.let { return it.await() }
        // Lazy: registered before it runs, so a join that ends at once never leaves a stale entry.
        val job = tasks.async(start = CoroutineStart.LAZY) { performHostJoin() }
        hostJoin = job
        try {
            job.await()
        } finally {
            if (hostJoin === job) hostJoin = null
        }
        currentCoroutineContext().ensureActive()
        if (!running) throw StageStopped()
    }

    private suspend fun performHostJoin() {
        // Without a commissioner and a chosen network, the phone stays on the network it is on.
        if (ssid.isEmpty() && commissioner == null) return
        if (ssid.isEmpty()) throw MultiviewStageFailure.Network()
        // The host phone must not try joining its own hotspot. Its local bridge may appear only
        // after the first camera associates.
        if (usePhoneHotspot) return
        val address = hostPath.join(StationNetwork(ssid, password, false)) ?: throw MultiviewStageFailure.Network()
        hostAddress = address
        ready = true
    }

    /** The wizard's Connect: checks the credentials a camera can carry, joins, saves the network. */
    public suspend fun configureNetwork(): Boolean {
        if (busy || configuringNetwork || assigned) return false
        configuringNetwork = true
        networkSetupError = null
        try {
            if (ssid.isEmpty() || ssid.toByteArray().size > 32 || password.toByteArray().size > 63) {
                throw MultiviewStageFailure.Message(MultiviewCopy.CHECK_NETWORK)
            }
            joinSharedNetwork()
            networks.save(stationNetwork)
            networkConfigured = true
            persistStage()
            return true
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            networkSetupError = e.message
            return false
        } finally {
            configuringNetwork = false
        }
    }

    // Foreground

    /** The app left or returned to the foreground. Members keep their links; repairs wait 3 s after a return. */
    public fun setApplicationActive(active: Boolean) {
        if (applicationActive == active) return
        activeState = active
        activityGeneration += 1
        host?.log("multiview: scene ${if (active) "active" else "inactive"}")
        if (active) foregroundAtMillis = clock()
        host?.applicationActivityChanged(active)
        refreshDiscovery()
    }

    /** Holds repairs for the foreground grace again (the app rebuilt its pictures). */
    public fun restartRepairGrace() {
        foregroundAtMillis = clock()
    }

    // Members

    /** Starts adding [camera] to [slot] unless that slot is busy. */
    public fun enqueueAdd(camera: Camera, slot: Int, experimental: Boolean = false) {
        enqueueAdd(camera, slot, experimental, remembered = null)
    }

    private fun enqueueAdd(camera: Camera, slot: Int, experimental: Boolean, remembered: MultiviewStageJournal.Camera?) {
        val member = members[slot]
        if (!running || !networkConfigured || closing || member.camera != null || member.connecting) return
        connectionJobs[slot]?.cancel()
        val _ = startConnection(slot) { performAdd(camera, slot, experimental, remembered) }
    }

    /**
     * Starts [work] as the slot's one connection, once the connection and the repair it replaces
     * have ended: an ending one still closes its link and its Bluetooth setup. Cancelling it cancels
     * what it waits for.
     */
    private fun startConnection(slot: Int, work: suspend () -> Unit): Job {
        val ending = listOfNotNull(connectionJobs[slot], endingRepairs.remove(slot))
        val job = tasks.launch {
            try {
                ending.forEach { it.join() }
            } catch (e: CancellationException) {
                ending.forEach { it.cancel() }
                throw e
            }
            work()
        }
        connectionJobs[slot] = job
        return job
    }

    /** [startConnection], for a caller that waits for it: cancelling the caller cancels it. */
    private suspend fun runConnection(slot: Int, work: suspend () -> Unit) {
        val job = startConnection(slot, work)
        try {
            job.join()
        } catch (e: CancellationException) {
            job.cancel()
            throw e
        }
    }

    /**
     * The operator's way out of a connect or a repair: ends both at once. Their jobs unwind on their
     * own and change nothing more on the member.
     */
    private fun interrupt(slot: Int) {
        val member = members[slot]
        connectionJobs[slot]?.cancel()
        member.repairJob?.let {
            it.cancel()
            endingRepairs[slot] = it
        }
        // The cancelled repair is no longer the member's: its late result changes nothing.
        member.repairJob = null
        member.recovering = false
        member.connecting = false
        member.publishing = false
        links[slot].close()
    }

    /**
     * Adds [camera] to [slot]: the host joins, the commissioner moves the camera onto the shared
     * network (or, without one, the camera is opened where it was seen), and the camera is found
     * and identified there before its picture starts.
     */
    public suspend fun add(camera: Camera, slot: Int, experimental: Boolean = false) {
        if (members[slot].connecting) return
        runConnection(slot) { performAdd(camera, slot, experimental, remembered = null) }
    }

    /**
     * [add], for a camera Reconnect last cameras reopens from its [remembered] record: its last
     * address is tried first, its Auto LUT choice returns, and where no commissioner reads its
     * identity again only the camera with its proven identity opens.
     */
    private suspend fun performAdd(
        camera: Camera, slot: Int, experimental: Boolean, remembered: MultiviewStageJournal.Camera?,
    ) {
        val member = members[slot]
        val reasons = ResourceAdmission.reasons(
            ResourceRequest(member.entryID, null, emptyList()),
            policy.qualification(camera, experimental),
            members.filter { it.camera != null }.map { ResourceRequest(it.entryID, null, emptyList()) },
            resourceBudget,
        )
        if (reasons.isNotEmpty()) {
            error = MultiviewCopy.NOT_QUALIFIED
            return
        }
        if (!running || !networkConfigured || closing || busy || member.connecting || member.camera != null ||
            members.any { other -> other.camera?.let { sameCamera(it, camera) } == true }
        ) {
            return
        }
        // A removed camera's address comes back only for that camera: another camera opened there
        // could be the removed one (a sighting has no identity to check it against).
        val kept = member.removedAddress
        if (kept != null && member.address.isEmpty() && kept.first == describe(camera).id) member.address = kept.second
        member.removedAddress = null
        if (remembered != null) {
            if (member.address.isEmpty() && StationSubnet.validAddress(remembered.address)) {
                member.address = remembered.address
            }
            member.lutEnabled = remembered.lutEnabled
        }
        member.connecting = true
        val connection = currentCoroutineContext()[Job]
        val progress: (String) -> Unit = { if (connection?.isActive != false) member.status = it }
        var client: StationCommission? = null
        member.camera = camera
        // A camera added past the layout's tiles (Reconnect into a remembered slot) is moved
        // onto a shown tile, or the layout grows to show it.
        revealMembers()
        member.experimental = experimental
        member.networkVerified = false
        member.status =
            if (commissioner?.asksApprovalOnCamera == true) MultiviewCopy.APPROVE_ON_CAMERA else MultiviewCopy.CONNECTING_PREVIEW
        refreshDiscovery()
        persistStage()
        var stage = "host Wi-Fi"
        try {
            joinSharedNetwork()
            val commissioner = commissioner
            if (commissioner == null) {
                stage = "LAN discovery"
                // A remembered camera's proven identity is expected again (a body's serial): a
                // different body at its address is refused, and a later Reconnect checks it too.
                val expected = remembered?.identity
                if (expected != null) member.identity = expected
                discoverPreview(slot, camera, expected)
                saveNetwork()
                return
            }
            stage = "Bluetooth pairing"
            val link = commissioner.connect(camera, progress)
            client = link
            stage = "camera Wi-Fi identity"
            val identity = link.identity()
            stage = "station join"
            val outcome = link.join(
                stationNetwork, identity, experimental,
                progress = progress,
                verifyOnNetwork = {
                    try {
                        discoverPreview(slot, camera, identity)
                    } catch (e: MultiviewStageFailure.Duplicate) {
                        // Final: the commissioner must not join this camera again.
                        throw StationVerifyFinal(e)
                    }
                    true
                },
            )
            member.identity = identity
            saveNetwork()
            if (outcome == StationCommissionOutcome.VERIFIED) return
            link.close()
            client = null
            stage = "LAN discovery"
            discoverPreview(slot, camera, identity, patience = JOINED_SEARCH)
        } catch (e: CancellationException) {
            throw e
        } catch (thrown: Exception) {
            val e = (thrown as? StationVerifyFinal)?.reason ?: thrown
            currentCoroutineContext().ensureActive()
            if (!running || e is StageStopped) return
            links[slot].close()
            member.status = MultiviewCopy.COULD_NOT_CONNECT
            member.failureMessage = (e as? MultiviewLinkRefused)?.message ?: failureText(e)
            host?.log("multiview: add failed stage=$stage error=${e.javaClass.simpleName}")
            // Keep the member for a discovery retry after a successful join.
        } finally {
            member.connecting = false
            client?.close()
            if (running) persistStage()
            refreshDiscovery()
            bluetooth.pump()
        }
    }

    /**
     * The operator's Reconnect: the known camera first, then its setup again. Without a commissioner
     * the setup again would open whatever camera answers at the address with no identity to check,
     * so a proven camera is only ever reopened as itself. It replaces a repair that is still
     * running; a first connect is left to finish (Remove cancels it).
     */
    public suspend fun reconnect(slot: Int) {
        val member = members[slot]
        if (!canReconnect(member) || member.camera == null) return
        if (member.recovering) interrupt(slot)
        runConnection(slot) { performReconnect(slot) }
    }

    /** Whether Reconnect may take the member's link now: never while a record command waits. */
    internal fun canReconnect(member: MultiviewMember<Camera>): Boolean =
        !busy && (member.recovering || !member.connecting) && !groupRecordingBusy && !member.recordingBusy

    private suspend fun performReconnect(slot: Int) {
        val member = members[slot]
        val camera = member.camera
        if (!canReconnect(member) || camera == null) return
        member.failureMessage = null
        member.budget.reset()
        if (member.identity != null) {
            val _ = performConnectPreview(slot)
            if (running && currentCoroutineContext().isActive && member.failureMessage != null && commissioner != null) {
                readd(slot)
            }
        } else {
            member.camera = null
            performAdd(camera, slot, member.experimental, remembered = null)
        }
    }

    /** Keeps every member's tile on screen (see [MultiviewStageState.reveal]). */
    internal fun revealMembers() {
        presentation.reveal(members.indices.filter { members[it].camera != null }.toSet())
    }

    // Reconnect last cameras

    /**
     * Remembered cameras seen nearby now, qualified and not on the stage, each with the camera the
     * scanner reported, in remembered slot order.
     */
    private fun reconnectable(): List<Pair<MultiviewStageJournal.Camera, Camera>> {
        val offered = addable().filter(policy::seenNearby)
        return rememberedCameras.mapNotNull { record ->
            offered.firstOrNull { describe(it).id == record.id }?.let { record to it }
        }
    }

    /**
     * How many remembered cameras Reconnect last cameras would open now: found nearby, qualified, not
     * on the stage, and with a free slot for each. Zero hides the action.
     */
    public val lastCamerasFound: Int
        get() {
            if (!running || !networkConfigured || closing || busy) return 0
            val free = members.count { it.camera == null && !it.connecting }
            return minOf(free, reconnectable().size)
        }

    /**
     * Reconnect last cameras: opens every remembered camera found nearby now through the same add as
     * the Add list, so the same identity checks run and a camera discovery does not offer (one
     * another device holds) is never taken. Each goes to its remembered slot when that is free, else
     * to the first free slot. Returns how many adds started.
     */
    public fun reconnectLastCameras(): Int {
        if (lastCamerasFound == 0) return 0
        val candidates = reconnectable()
        // The first free tile is the first in the operator's order.
        val free = presentation.order.filter { members[it].camera == null && !members[it].connecting }.toMutableList()
        val plan = mutableListOf<Triple<Int, MultiviewStageJournal.Camera, Camera>>()
        for ((record, camera) in candidates) {
            if (record.slot in free) {
                plan += Triple(record.slot, record, camera)
                free.remove(record.slot)
            }
        }
        for ((record, camera) in candidates) {
            if (plan.any { it.second.id == record.id }) continue
            val slot = free.firstOrNull() ?: break
            plan += Triple(slot, record, camera)
            free.removeAt(0)
        }
        host?.log("multiview: reconnect last cameras count=${plan.size}")
        for ((slot, record, camera) in plan) {
            enqueueAdd(camera, slot, record.experimental && offersExperimentalJoin, record)
        }
        return plan.size
    }

    private suspend fun readd(slot: Int) {
        val member = members[slot]
        val camera = member.camera ?: return
        if (busy || groupRecordingBusy || member.recordingBusy) return
        returnLiveView(slot)
        val experimental = member.experimental
        val lutEnabled = member.lutEnabled
        clear(slot)
        member.lutEnabled = lutEnabled
        performAdd(camera, slot, experimental, remembered = null)
    }

    /** Sets the camera up again through the experimental shared Wi-Fi path. */
    public suspend fun tryExperimentalNetwork(slot: Int) {
        if (!offersExperimentalJoin) return
        val camera = members[slot].camera ?: return
        if (!remove(slot)) return
        runConnection(slot) { performAdd(camera, slot, true, remembered = null) }
    }

    /** Finds the member's known camera on the shared network again and restarts its picture. */
    public suspend fun connectPreview(slot: Int) {
        if (members[slot].connecting) return
        runConnection(slot) { val _ = performConnectPreview(slot) }
    }

    private enum class PreviewSearch {
        OPENED,

        /** Not found, and the member's budget has another automatic attempt. */
        MISSED,

        /** Stopped, refused or out of attempts: nothing tries again by itself. */
        ENDED,
    }

    /**
     * [automatic]: one of the budget's own attempts, which fails the member only when it was the last
     * one or the failure is final (a duplicate, the link's own refusal).
     */
    private suspend fun performConnectPreview(slot: Int, automatic: Boolean = false): PreviewSearch {
        val member = members[slot]
        val camera = member.camera
        val identity = member.identity
        if (!running || closing || busy || member.connecting || camera == null || identity == null) return PreviewSearch.ENDED
        member.connecting = true
        try {
            discoverPreview(slot, camera, identity)
            return PreviewSearch.OPENED
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            if (!running || e is StageStopped) return PreviewSearch.ENDED
            links[slot].close()
            member.publishing = false
            member.controlHost = null
            val final = e is MultiviewLinkRefused || e is MultiviewStageFailure.Duplicate
            if (automatic && !final && member.budget.used < member.budget.limit) {
                member.status = MultiviewCopy.RECONNECTING
                return PreviewSearch.MISSED
            }
            member.status = MultiviewCopy.COULD_NOT_CONNECT_PREVIEW
            member.failureMessage = when (e) {
                is MultiviewLinkRefused -> e.message
                is MultiviewStageFailure.Duplicate -> MultiviewCopy.DUPLICATE
                else -> MultiviewCopy.COULD_NOT_RESTORE
            }
            member.budget.exhaust()
            return PreviewSearch.ENDED
        } finally {
            member.connecting = false
            if (running) persistStage()
            bluetooth.pump()
        }
    }

    /**
     * The known address first, then the subnet in two passes (other members excluded), or only the
     * known address when the integration's cameras are never probed. With [patience] (the camera
     * accepted this network moments ago) the passes repeat until it answers or that time is over.
     * When nothing opened and the link refused a camera with its own copy ([MultiviewLinkRefusal]),
     * that copy is the failure, not "not found".
     */
    private suspend fun discoverPreview(slot: Int, camera: Camera, identity: ByteArray?, patience: Duration? = null) {
        val member = members[slot]
        val link = links[slot]
        link.close()
        // A closed link publishes nothing: no repair may start on it while the search runs.
        member.publishing = false
        member.controlHost = null
        member.recordingAvailable = false
        var refusal: MultiviewLinkRefused? = null
        suspend fun attempt(): Boolean = try {
            // Another tile is finding out whose camera answers there: it may be this one.
            while (addressReserved(member.address, member)) delay(250.milliseconds)
            openPreview(slot, camera, identity)
            true
        } catch (e: CancellationException) {
            throw e
        } catch (e: StageStopped) {
            throw e
        } catch (e: MultiviewStageFailure.Duplicate) {
            throw e
        } catch (e: Exception) {
            if (e is MultiviewLinkRefusal) refusal = MultiviewLinkRefused(e.operatorMessage)
            false
        }
        if (StationSubnet.validAddress(member.address) && attempt()) return
        if (!policy.discoversByProbe) {
            val sighted = sightingAddress?.invoke(camera)
            if (sighted != null && sighted != member.address && StationSubnet.validAddress(sighted)) {
                member.address = sighted
                if (attempt()) return
            }
            refusal?.let { throw it }
            throw MultiviewStageFailure.Message(MultiviewCopy.NOT_FOUND)
        }
        val started = monotonic()
        var pass = 0
        while (true) {
            pass += 1
            currentCoroutineContext().ensureActive()
            if (!running) throw StageStopped()
            val left = patience?.let { it - (monotonic() - started) }
            member.status =
                left?.let { MultiviewCopy.finding(it.inWholeSeconds.coerceAtLeast(0)) } ?: MultiviewCopy.finding(pass, 2)
            // Read again for each pass: another tile may have proved an address since the last.
            val excluded = members.filter { it !== member }.mapNotNull { it.controlHost }.map(policy::hostKey).toSet()
            val candidates = probeCandidates(link, excluded)
            for (address in candidates) {
                if (!running) throw StageStopped()
                member.address = address
                if (attempt()) return
                link.close()
                member.controlHost = null
            }
            if (left != null) {
                // A camera that refused twice is there and says why: longer does not help.
                if (left <= Duration.ZERO || (refusal != null && pass > 1)) break
                delay(2.seconds)
            } else {
                if (pass == 2) break
                delay(3.seconds)
            }
        }
        refusal?.let { throw it }
        throw MultiviewStageFailure.Message(MultiviewCopy.NOT_FOUND)
    }

    /** Hosts on this phone's subnet where a camera of the link's integration answers, [probeWidth] at a time, at most eight. */
    private suspend fun probeCandidates(link: Link, excluded: Set<String>): List<String> {
        val hotspot = watchesHotspot
        val local = hostPath.address(hotspot)
        val mask = hostPath.netmask(hotspot)
        val all = if (local != null && mask != null) StationSubnet.hosts(local, mask) else null
        all ?: throw MultiviewStageFailure.Message(MultiviewCopy.UNSUPPORTED_SUBNET)
        val hosts = all.filter { policy.hostKey(it) !in excluded }
        val network = stationNetwork
        val found = mutableListOf<String>()
        for (batch in hosts.chunked(probeWidth)) {
            currentCoroutineContext().ensureActive()
            if (!running) throw StageStopped()
            val answered = coroutineScope {
                batch.map { host -> async { contained("probe") { link.probe(host, network) } == true } }.awaitAll()
            }
            found += batch.filterIndexed { index, _ -> answered[index] }
            if (found.size >= 8) break
        }
        return found.take(8)
    }

    private fun addressReserved(address: String, member: MultiviewMember<Camera>): Boolean =
        addressReservations[policy.hostKey(address)].let { it != null && it != member.id }

    private suspend fun openPreview(slot: Int, camera: Camera, identity: ByteArray?) {
        val member = members[slot]
        val link = links[slot]
        val address = member.address
        val key = policy.hostKey(address)
        val holder = addressReservations[key]
        if (holder != null && holder != member.id) throw MultiviewStageFailure.Unavailable()
        addressReservations[key] = member.id
        try {
            if (!running || !StationSubnet.validAddress(address) ||
                members.any { it !== member && it.controlHost?.let(policy::hostKey) == key }
            ) {
                throw MultiviewStageFailure.Message(MultiviewCopy.UNAVAILABLE_ADDRESS)
            }
            member.publishing = false
            val proven = link.open(camera, address, identity, stationNetwork)
            endIfCancelled(link)
            if (members.any { it !== member && it.identity?.contentEquals(proven) == true }) {
                link.close()
                throw MultiviewStageFailure.Duplicate()
            }
            if (!running) {
                link.close()
                throw StageStopped()
            }
            if (identity == null) member.identity = proven
            member.networkVerified = true
            if (!policy.hasPreview(camera)) {
                link.close()
                member.failureMessage = null
                member.status = MultiviewCopy.VERIFIED_WITHOUT_PREVIEW
                host?.log("multiview: experimental LAN identity verified; preview unavailable")
                return
            }
            link.startPreview(camera)
            endIfCancelled(link)
            if (!running) {
                link.close()
                throw StageStopped()
            }
            member.publishing = true
        } finally {
            if (addressReservations[key] == member.id) addressReservations.remove(key)
        }
    }

    /** A link that opened for a connection the operator already ended is closed again. */
    private suspend fun endIfCancelled(link: Link) {
        if (currentCoroutineContext().isActive) return
        link.close()
        currentCoroutineContext().ensureActive()
    }

    /**
     * Clears [slot], ending the connect or repair it is in. Its camera stays on the shared network
     * and keeps recording; no camera command is sent.
     */
    public fun remove(slot: Int): Boolean {
        if (busy || groupRecordingBusy || members[slot].recordingBusy) return false
        returnLiveView(slot)
        interrupt(slot)
        clear(slot)
        return true
    }

    private fun clear(slot: Int) {
        val member = members[slot]
        member.budget.reset()
        member.pathLostAtMillis = null
        member.failureMessage = null
        links[slot].close()
        member.removedAddress = member.camera?.let { describe(it).id to member.address }
        member.address = ""
        member.camera = null
        member.networkVerified = false
        member.experimental = false
        member.lutEnabled = true
        member.identity = null
        member.controlHost = null
        member.recordingAvailable = false
        member.recordingNote = null
        member.publishing = false
        member.status = MultiviewCopy.ADD_CAMERA
        member.onChange?.invoke(MultiviewMemberChange.REMOVED)
        persistStage()
        refreshDiscovery()
        bluetooth.pump()
    }

    // Repair

    /**
     * Runs one member's repair check now, under the same rules as the tick: its link saw a fault
     * that should not wait for the next one, such as a lost reference picture.
     */
    public fun checkPicture(slot: Int) {
        tasks.launch { if (running) repairTick(slot) }
    }

    private suspend fun repairTick(slot: Int) {
        if (contained("repair") { monitorPreview(slot) } == null) {
            waitForOperator(members[slot], MultiviewCopy.COULD_NOT_RESTORE)
        }
    }

    /**
     * The coordinator's half of repair: when a member may repair, the 45 s path-loss rule, and the
     * rejoin within the member's budget. The member's link decides and runs the repair.
     */
    private fun monitorPreview(slot: Int) {
        val member = members[slot]
        val link = links[slot]
        val now = clock()
        if (!applicationActive || now - foregroundAtMillis <= 3_000 || busy || member.recovering ||
            member.budget.exhausted || !member.publishing || member.camera == null ||
            host?.showsPicture(slot) == false
        ) {
            return
        }
        val pathReady = pathAddress() != null
        if (pathReady) {
            member.pathLostAtMillis = null
        } else if (member.pathLostAtMillis == null) {
            member.pathLostAtMillis = now
        }
        val generation = activityGeneration
        val context = MultiviewRepairContext(
            pathReady = pathReady,
            running = { running },
            applicationActive = { applicationActive },
            foregroundUnchanged = { activityGeneration == generation },
            pathAvailable = { pathAddress() != null },
            beginAttempt = { member.budget.beginAttempt() },
            observeHealth = { healthy -> member.budget.observe(healthy, monotonic()) },
            bluetoothTurn = { bluetooth.turn() },
        )
        when (val step = link.repair(context)) {
            MultiviewRepairStep.Healthy -> {
                if (!pathReady && now - (member.pathLostAtMillis ?: now) > 45_000) {
                    member.budget.exhaust()
                    member.failureMessage = MultiviewCopy.SHARED_NETWORK_LOST
                }
            }
            MultiviewRepairStep.Handled -> Unit
            is MultiviewRepairStep.WaitForOperator -> waitForOperator(member, step.message)
            is MultiviewRepairStep.Repair -> {
                member.recovering = true
                member.recoveringSince = monotonic()
                val deadline = link.repairDeadline
                val job = tasks.launch(start = CoroutineStart.LAZY) {
                    try {
                        val result = try {
                            MultiviewRepairResult.race(deadline, tasks, step.run)
                        } catch (e: CancellationException) {
                            // Only the link's own step was cancelled: the next tick judges again.
                            ensureActive()
                            MultiviewRepairResult.Done
                        } catch (e: Exception) {
                            // A repair that throws fails its member, as one that gave up.
                            host?.log("multiview: repair failed ${e.javaClass.simpleName}")
                            MultiviewRepairResult.WaitForOperator(MultiviewCopy.COULD_NOT_RESTORE)
                        }
                        // Only the member's current repair acts: Remove or a newer repair replaced it.
                        if (member.repairJob === coroutineContext[Job]) {
                            when (result) {
                                MultiviewRepairResult.Done -> Unit
                                MultiviewRepairResult.Rejoin -> rejoinWhenAvailable(slot)
                                is MultiviewRepairResult.WaitForOperator -> waitForOperator(member, result.message)
                            }
                        }
                    } finally {
                        // An older repair never clears a newer one's state.
                        if (member.repairJob === coroutineContext[Job]) {
                            member.recovering = false
                            member.repairJob = null
                        }
                    }
                }
                member.repairJob = job
                job.start()
            }
        }
    }

    /** No automatic repair remains for this member: it shows why and offers Reconnect. */
    private fun waitForOperator(member: MultiviewMember<Camera>, message: String) {
        member.budget.exhaust()
        member.failureMessage = message
    }

    private suspend fun rejoinWhenAvailable(slot: Int) {
        val member = members[slot]
        // One discovery owner; waiting members do not spend their budget.
        while (busy && running) delay(200.milliseconds)
        if (!running || member.camera == null) return
        if (!member.budget.beginAttempt()) {
            member.failureMessage = MultiviewCopy.COULD_NOT_RESTORE
            return
        }
        // A camera that is off the network for a moment gets the budget's other attempts too.
        while (performConnectPreview(slot, automatic = true) == PreviewSearch.MISSED) {
            delay(3.seconds)
            if (!running || member.camera == null || !member.budget.beginAttempt()) return
        }
    }

    // Live View and editors

    internal fun canOpenLiveView(slot: Int): Boolean {
        val member = members[slot]
        return borrowedLiveView == null && !closing && member.camera != null &&
            member.controlHost != null && !member.restoring
    }

    private fun liveViewEndpoint(slot: Int): LiveViewEndpoint? {
        val member = members[slot]
        if (closing || member.restoring) return null
        val camera = member.camera ?: return null
        val route = member.controlHost ?: return null
        val session = links[slot].session
        val snapshot = session.snapshots.value
        if (snapshot.session != session.id) return null
        return LiveViewEndpoint(
            slot, describe(camera).id, member.identity?.toList(), route, snapshot.session, snapshot.epoch,
        )
    }

    /** Lends [slot]'s member to the app's Live View once its control path is up. Any settings editor closes first. */
    public fun openLiveView(slot: Int): Boolean {
        closeEditors()
        if (!canOpenLiveView(slot)) return false
        val lender = host ?: return false
        val endpoint = liveViewEndpoint(slot) ?: return false
        val lease = SessionLease(endpoint) { returning ->
            if (liveViewLease === returning) {
                liveViewLease = null
                lender.closeLiveView()
            }
        }
        openingLiveView = lease
        try {
            if (!lender.openLiveView(slot)) return false
            if (lease.isReleased || host !== lender || liveViewEndpoint(slot) != endpoint) {
                lender.closeLiveView()
                return false
            }
            liveViewLease = lease
            return true
        } finally {
            openingLiveView = null
        }
    }

    private fun returnLiveView(slot: Int) {
        if (borrowedLiveView?.source?.slot == slot) closeLiveView()
    }

    public fun closeLiveView() {
        borrowedLiveView?.release()
    }

    /** A borrowed member cannot also take stage edits. The host checks its own link readiness. */
    public fun controlsAvailable(slot: Int): Boolean {
        val member = members[slot]
        return borrowedLiveView?.source?.slot != slot &&
            member.camera != null && member.controlHost != null && !member.connecting && !member.restoring &&
            !busy && !closing && applicationActive && member.recordingAvailable && !groupRecordingBusy &&
            !member.recordingBusy && host?.admitsControls(slot) != false
    }

    /**
     * Opens the one editor lease on [slot] (closing any other); null when the member cannot be
     * edited. The lease names the member's session and control epoch.
     */
    public fun openEditorLease(slot: Int): EditorLease? {
        closeEditors()
        if (borrowedLiveView?.source?.slot == slot) return null
        return runCatching {
            editorLeases.open(members[slot].entryID, multicamGroup(listOf(slot)), multicamSnapshot(listOf(slot)))
        }.getOrNull()
    }

    /** Whether [lease] still admits a change on [slot] (not retired, member editable). */
    public fun editorAdmits(lease: EditorLease, slot: Int): Boolean =
        editorLeases.refusal(lease, multicamGroup(listOf(slot)), multicamSnapshot(listOf(slot))) == null &&
            controlsAvailable(slot)

    public fun closeEditors() {
        editorLeases.closeAll()
        host?.closeEditors()
    }

    // Journal

    private fun savedCameras(): List<MultiviewStageJournal.Camera> = members.mapIndexedNotNull { slot, member ->
        val camera = member.camera ?: return@mapIndexedNotNull null
        val record = describe(camera)
        MultiviewStageJournal.Camera(
            slot = slot, id = record.id, name = record.name, modelId = record.modelId, identity = member.identity,
            deviceAddress = record.deviceAddress, address = member.address, experimental = member.experimental,
            lutEnabled = member.lutEnabled,
        )
    }

    /**
     * Writes the journal: presentation, members, cleanup and the remembered cameras; deletes it when
     * nothing is left.
     */
    public fun persistStage(): Boolean {
        if (!networkConfigured && pendingReset.isEmpty() && rememberedCameras.isEmpty()) {
            if (!cleanupJournalWritten) return true
            val success = journal.save(null)
            if (success) cleanupJournalWritten = false
            return success
        }
        val saved = savedCameras()
        val success = journal.save(
            MultiviewStageJournal.Stage(
                ssid = if (networkConfigured) ssid else "",
                hotspot = usePhoneHotspot,
                layout = presentation.layout.rawValue,
                focusedIndex = presentation.selected,
                cameras = saved,
                pendingReset = if (running && !closing) {
                    MultiviewStageJournal.cleanupTargets(pendingReset, saved)
                } else {
                    pendingReset
                },
                returnedToCameraWiFi = !running && pendingReset.isEmpty(),
                fill = presentation.fill,
                remembered = rememberedCameras.ifEmpty { null },
            ),
        )
        if (!success) host?.log("multiview: could not save stage")
        if (success && !networkConfigured) cleanupJournalWritten = true
        return success
    }

    /** Restores from the saved journal (when valid for this stage's slots). */
    public fun restoreStage() {
        restoreStage(journal.load()?.validated(links.size))
    }

    /**
     * A new stage always asks for a network and starts with empty slots. A saved stage supplies
     * presentation, cleanup obligations and the cameras Reconnect last cameras offers; it never
     * chooses a network or reconnects cameras by itself.
     */
    public fun restoreStage(saved: MultiviewStageJournal.Stage?) {
        val stage = saved ?: return
        rememberedCameras = MultiviewStageJournal.fitting(
            stage.cameras.ifEmpty { stage.remembered.orEmpty() },
            links.size,
        ).sortedBy { it.slot }
        pendingReset = stage.pendingReset.orEmpty()
        if (stage.returnedToCameraWiFi != true) {
            pendingReset = MultiviewStageJournal.cleanupTargets(pendingReset, stage.cameras)
        }
        cleanupJournalWritten = pendingReset.isNotEmpty()
        presentation.importLegacy(
            MultiviewStagePreferences(
                layout = MultiviewStageLayout.entries.firstOrNull { it.rawValue == stage.layout }
                    ?: MultiviewStageLayout.CENTER_STAGE,
                selected = stage.focusedIndex,
                fill = stage.fill == true,
            ),
        )
        // Migrate unfinished camera cleanup before a new camera is added. With no cleanup, retain
        // the last preferences even if setup is cancelled.
        if (cleanupJournalWritten) persistStage()
    }

    // Close

    /**
     * Closes every member's link first, then returns each camera to its own access point in
     * parallel. Unfinished returns stay in the journal for the next close.
     */
    public suspend fun closeStage(): Boolean {
        closeEditors()
        if (closing) return false
        closing = true
        try {
            networkScanJob?.let { job ->
                job.cancel()
                val _ = runCatching { job.join() }
            }
            if (running) {
                val saved = savedCameras()
                pendingReset = MultiviewStageJournal.cleanupTargets(pendingReset, saved)
                if (saved.isNotEmpty()) rememberedCameras = saved
            }
            persistStage()
            stop()
            // The returns finish for a cancelled caller too (Swift awaits them the same way).
            withContext(NonCancellable) {
                coroutineScope {
                    for (saved in pendingReset) launch { resetStationOnce(saved) }
                }
            }
        } finally {
            persistStage()
            closing = false
        }
        if (pendingReset.isNotEmpty()) {
            error = pendingReset.firstNotNullOfOrNull { deferredReturns[it.id] } ?: MultiviewCopy.CLOSE_CLEANUP_FAILED
            return false
        }
        return true
    }

    /**
     * One camera's return, shared by a scan's completion, close and restored cleanup. Its task
     * survives the caller's cancellation and prevents two returns for the same camera.
     */
    public suspend fun resetStationOnce(saved: MultiviewStageJournal.Camera): Boolean {
        stationResetTasks[saved.id]?.let { return it.await() == StationRestoreResult.Restored }
        if (pendingReset.none { it.id == saved.id }) return true
        val commissioner = commissioner
        val task = tasks.async(start = CoroutineStart.LAZY) {
            try {
                // A return that is cancelled or throws stays in the journal for the next close.
                val result = try {
                    commissioner?.restoreAccessPoint(
                        StationCameraRecord(saved.id, saved.name, saved.modelId, saved.deviceAddress),
                    ) ?: StationRestoreResult.Restored
                } catch (e: Exception) {
                    host?.log("multiview: camera return ended ${e.javaClass.simpleName}")
                    StationRestoreResult.Failed
                }
                when (result) {
                    StationRestoreResult.Restored -> {
                        pendingReset = pendingReset.filter { it.id != saved.id }
                        deferredReturns.remove(saved.id)
                    }
                    is StationRestoreResult.Deferred -> deferredReturns[saved.id] = result.message
                    StationRestoreResult.Failed -> deferredReturns.remove(saved.id)
                }
                persistStage()
                result
            } finally {
                stationResetTasks.remove(saved.id)
            }
        }
        stationResetTasks[saved.id] = task
        return task.await() == StationRestoreResult.Restored
    }

    public companion object {
        /** How long a repair runs before the tile shows it ([MultiviewMember.restoring]). */
        private val RESTORE_NOTICE = 1_500.milliseconds

        /**
         * How long an add looks for a camera that accepted the network. Associating, an address from
         * the router and the camera's control port take longer than two passes on a busy network; the
         * single-camera connection waits the same minute.
         */
        private val JOINED_SEARCH = 60.seconds

        /**
         * Nearby discovery feeds the Add list and network setup, and stays up while a camera
         * connects. A full stage, or an inactive app with nothing connecting, has no consumer for it.
         */
        public fun needsDiscovery(
            running: Boolean,
            applicationActive: Boolean,
            hasEmptySlot: Boolean,
            connecting: Boolean,
        ): Boolean = running && (hasEmptySlot || connecting) && (applicationActive || connecting)
    }
}
