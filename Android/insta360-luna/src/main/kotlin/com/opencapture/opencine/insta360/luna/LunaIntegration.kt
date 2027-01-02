package com.opencapture.opencine.insta360.luna

import com.opencapture.opencine.core.CameraDeviceID
import com.opencapture.opencine.core.CameraIntegration
import com.opencapture.opencine.core.CameraProfile
import com.opencapture.opencine.core.CameraSession
import com.opencapture.opencine.core.ConnectTarget
import com.opencapture.opencine.core.ConnectedCamera
import com.opencapture.opencine.core.CameraServices
import com.opencapture.opencine.media.CameraMediaService
import com.opencapture.opencine.insta360.shell.CameraMediaServiceSource
import com.opencapture.opencine.core.ConnectionAttemptID
import com.opencapture.opencine.core.ConnectionEvent
import com.opencapture.opencine.core.ConnectionFailure
import com.opencapture.opencine.core.ConnectionPhase as CorePhase
import com.opencapture.opencine.core.ConnectionProgress
import com.opencapture.opencine.core.ConnectionPrompt
import com.opencapture.opencine.core.ConnectionStep
import com.opencapture.opencine.core.DiscoveryMode
import com.opencapture.opencine.core.IntegrationPresentation
import com.opencapture.opencine.core.IntegrationID
import com.opencapture.opencine.core.NearbyCamera
import com.opencapture.opencine.core.RecoveryAction
import com.opencapture.opencine.core.RouteDraft
import com.opencapture.opencine.core.RouteKind
import com.opencapture.opencine.core.SavedCamera
import com.opencapture.opencine.core.SavedRoute
import com.opencapture.opencine.core.StationRoutes
import com.opencapture.opencine.insta360.shell.CameraIdentity
import com.opencapture.opencine.insta360.shell.ConnectionPhase
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.flow.emitAll
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/** A Wi-Fi or hotspot setup the camera joins (station mode; Swift `LunaStationNetwork`). Never shows the password. */
data class LunaStationNetwork(
    val ssid: String,
    val password: String,
    /** This phone's hotspot rather than a router's Wi-Fi. */
    val hotspot: Boolean,
) {
    override fun toString(): String = "LunaStationNetwork($ssid, hotspot: $hotspot, password: <redacted>)"
}

/** How a connect reaches the camera (Swift `LunaRoute`). */
sealed interface LunaRoute {
    /**
     * This phone joins the camera's own Wi-Fi. [restoreAccessPoint]: a setup may have moved the
     * camera onto another network, so it is asked back onto its own first.
     */
    data class CameraWiFi(val restoreAccessPoint: Boolean = false) : LunaRoute
    /** The camera joins this network over Bluetooth and is found there. */
    data class Station(val network: LunaStationNetwork) : LunaRoute
}

private val NO_NOTE = MutableStateFlow<String?>(null).asStateFlow()

/**
 * What [LunaIntegration] needs from the Luna backend (Swift `LunaConnectPort`): discovery, one
 * connection, its session, and forgetting a camera's saved Wi-Fi. [LunaBackend] is the one
 * implementation; tests script a fake.
 */
interface LunaConnectPort : CameraMediaServiceSource {
    val phase: StateFlow<ConnectionPhase>
    val found: StateFlow<List<CameraIdentity>>
    val joinedSSID: StateFlow<String?>
    /** The body the last connection identified; null when none was read. */
    val connectedModel: LunaModel? get() = null
    /** The serial proved on the current control link, absent before verification. */
    val connectedSerial: String? get() = null
    /** Why the last attempt failed, typed; `null` while none has. */
    val failureDetail: StateFlow<ConnectionFailure?>
    /** `true` while discovery cannot run: radio off, permission denied or the scanner refused. */
    val scanBlocked: StateFlow<Boolean>
    /** The connection job [connect] started; it keeps running while the camera is live. */
    val attempt: Job?
    fun startScan()
    fun stopScan()
    /** Whether this run has heard the camera advertise, so Bluetooth can reach it now. */
    fun hasSeen(id: String): Boolean
    /** Whether saved camera Wi-Fi exists for a camera that is not advertising. */
    suspend fun hasSavedWiFi(id: String): Boolean
    fun connect(id: String)
    fun disconnect()
    /** A new core session for the next connection; the previous one closes as replaced. */
    fun openSession(): CameraSession
    /** Drops the camera's saved Wi-Fi off Main. The approval identity stays. */
    suspend fun forget(id: String)
    /**
     * The connect over [route]: camera Wi-Fi as [connect], or moving the camera onto a Wi-Fi or
     * hotspot setup and finding it there. A port without station mode connects over camera Wi-Fi only.
     */
    fun connect(id: String, route: LunaRoute) {
        if (route is LunaRoute.Station) throw UnsupportedOperationException("This camera connects over its own Wi-Fi only.")
        connect(id)
    }
    /** A saved camera can also supply an identity from before this installation's Wi-Fi cache. */
    fun connect(id: String, route: LunaRoute, expectedSerial: String?) = connect(id, route)
    /** The password this phone keeps for a Wi-Fi or hotspot setup, read off Main. */
    suspend fun stationPassword(network: String, hotspot: Boolean): String? = null
    /** Keeps a Wi-Fi or hotspot setup's password on this phone, off Main. */
    suspend fun saveStation(network: LunaStationNetwork) {}
    /** A setup's live text (where the camera is going, the network search); `null` otherwise. */
    val stationNote: StateFlow<String?> get() = NO_NOTE
    /**
     * One try at asking the camera back onto its own Wi-Fi over Bluetooth (authorize, access point
     * mode, disconnect). Ends this port's connection first; never a record command. A port without
     * Bluetooth cannot move a camera, so it has nothing to return. Throws only cancellation.
     */
    suspend fun returnToAccessPoint(id: String): LunaAccessPointReturn =
        LunaAccessPointReturn.Failed(LunaAccessPointReturn.unsupported)
}

/** The Luna failures with the copy the backend has always shown (Swift `ConnectionFailure.luna`). */
object LunaFailures {
    val INTEGRATION: IntegrationID = LunaCameraSession.INTEGRATION

    fun failure(
        reason: ConnectionFailure.Reason,
        code: String,
        message: String,
        phase: CorePhase? = null,
        actions: List<RecoveryAction> = listOf(RecoveryAction.Retry),
    ) = ConnectionFailure(reason, phase, "Couldn’t connect over Camera Wi-Fi", message, actions, "${INTEGRATION.rawValue}.$code")

    /**
     * A connect that failed in [phase]: the operator copy is chosen by the phase it failed in.
     * [advertising] is false when this run has not heard the camera, so it is off or out of range.
     */
    fun connect(phase: ConnectionPhase, advertising: Boolean = true): ConnectionFailure = when {
        phase == ConnectionPhase.CONNECTING_GATT && !advertising -> cameraMissing
        else -> byPhase(phase)
    }

    /** The camera did not answer and this run never heard it: it is off or out of range. */
    val cameraMissing = failure(
        ConnectionFailure.Reason.NotFound, "bluetooth.camera-missing",
        "The camera did not answer. Make sure it is turned on and nearby, then try again.", CorePhase.LINK,
    )

    private fun byPhase(phase: ConnectionPhase): ConnectionFailure = when (phase) {
        ConnectionPhase.AWAITING_APPROVAL -> failure(
            ConnectionFailure.Reason.NotApproved, "approval.incomplete",
            "Camera approval was not completed. Wake Luna and accept the connection on its screen.", CorePhase.AWAITING_APPROVAL,
        )
        ConnectionPhase.JOINING_WIFI -> failure(
            ConnectionFailure.Reason.JoinFailed, "wifi.join-failed",
            "Could not join Luna Wi-Fi. Keep the camera awake and accept Android's Wi-Fi connection request.", CorePhase.JOINING_NETWORK,
        )
        ConnectionPhase.LIVE -> failure(
            ConnectionFailure.Reason.LinkLost, "link.dropped", "The camera feed disconnected. Wake Luna and tap Retry.", CorePhase.LINK,
        )
        ConnectionPhase.OPENING_DATALINK -> failure(
            ConnectionFailure.Reason.Other, "video.not-started",
            "The camera Wi-Fi connected, but live view did not start. Close the Insta360 app and try again.", CorePhase.LINK,
        )
        else -> failure(
            ConnectionFailure.Reason.Other, "connect.failed",
            "Could not connect to Luna. Keep it awake, close the Insta360 app, and try again.", corePhase(phase),
        )
    }

    fun scanFailed(code: Int) = failure(
        ConnectionFailure.Reason.Permission(ConnectionFailure.Permission.NEARBY_DEVICES), "bluetooth.scan-failed",
        "Bluetooth scanning could not start ($code). Check Nearby devices permission.",
        actions = listOf(RecoveryAction.OpenSettings, RecoveryAction.Retry),
    )

    /**
     * Bluetooth reached a camera that is no supported Luna (Swift `model.unsupported`): it names
     * the camera and what [appName] supports.
     */
    fun unsupportedModel(reported: String, appName: String) = failure(
        ConnectionFailure.Reason.Unsupported, "model.unsupported",
        LunaModel.unsupportedMessage(reported, appName), CorePhase.NEGOTIATING,
    )

    val discoveryDenied = failure(
        ConnectionFailure.Reason.Permission(ConnectionFailure.Permission.NEARBY_DEVICES), "bluetooth.denied",
        "Allow Nearby devices and location access to discover your camera.",
        actions = listOf(RecoveryAction.OpenSettings, RecoveryAction.Retry),
    )

    /** The backend's link phase as the core phase (the same mapping [LunaCameraSession] reports). */
    fun corePhase(phase: ConnectionPhase): CorePhase? = when (phase) {
        ConnectionPhase.CONNECTING_GATT, ConnectionPhase.PAIRING -> CorePhase.NEGOTIATING
        ConnectionPhase.AWAITING_APPROVAL -> CorePhase.AWAITING_APPROVAL
        ConnectionPhase.READING_WIFI_CREDS, ConnectionPhase.JOINING_WIFI -> CorePhase.JOINING_NETWORK
        ConnectionPhase.SCANNING, ConnectionPhase.OPENING_DATALINK, ConnectionPhase.LIVE -> CorePhase.LINK
        ConnectionPhase.IDLE, ConnectionPhase.FAILED -> null
    }
}

/**
 * The Luna [CameraIntegration] (Swift `LunaIntegration`): passive Bluetooth discovery, one
 * connection at a time over the backend's Bluetooth bootstrap or saved Wi-Fi, approval and
 * network-join prompts, typed failures with the backend's copy, and forget. Collect on the main
 * thread, like the backend.
 */
class LunaIntegration(
    private val port: LunaConnectPort,
    private val now: () -> Long = System::currentTimeMillis,
    /** The grace loop's pause; tests run it on their virtual clock. */
    private val sleep: suspend (Long) -> Unit = { delay(it) },
) : CameraIntegration {
    override val id: IntegrationID = LunaCameraSession.INTEGRATION
    /** One profile per supported body ([LunaModel.supported]), titled with its name. */
    override val profiles: List<CameraProfile> =
        LunaModel.supported.map { model ->
            CameraProfile(
                "${id.rawValue}.${model.name.lowercase().replace(' ', '-')}", model.name,
                setOf(RouteKind.CAMERA_ACCESS_POINT, RouteKind.INFRASTRUCTURE_NETWORK, RouteKind.PHONE_HOTSPOT),
                StationRoutes.MOVING,
            )
        }
    override val discoveryModes: Set<DiscoveryMode> = setOf(DiscoveryMode.PASSIVE)

    /** A nearby card pairs at once (the camera approves it); setups keep their kind's name. */
    override val presentation: IntegrationPresentation =
        IntegrationPresentation(nearbyTap = IntegrationPresentation.NearbyTap.CONNECT, namesSetups = false)

    private var listening = 0
    // A saved camera can still be waiting for an advert when the next selection arrives.
    private var pendingDial: ConnectionAttemptID? = null

    /**
     * Stores a record before an attempt that moves the camera: the setup being added and the move
     * itself are remembered first, so a later camera Wi-Fi connect asks the camera back onto its own
     * access point even when this attempt fails. The app upserts it. A record made from a sighting
     * (no routes yet) is stored only once the camera starts to move, so an attempt that fails before
     * then leaves no saved camera behind.
     */
    var saveRecord: (SavedCamera) -> Unit = {}

    companion object {
        /** The connect card's plan over camera Wi-Fi, in the order the backend runs it. */
        val STEPS = StationRoutes.steps(null)
        /** The plan for a route: camera Wi-Fi, or moving the camera to a Wi-Fi or hotspot setup. */
        fun steps(route: SavedRoute?): List<ConnectionStep> = StationRoutes.steps(route)
        const val APPROVE = "Approve on the camera"
        /** How long a saved connection gives Bluetooth to hear the camera before saved Wi-Fi. */
        const val SIGHTING_GRACE_MS = 4_000L
        const val SIGHTING_STEP_MS = 100L

        /**
         * The target that moves a camera seen over Bluetooth onto [onto] and finds it there, as
         * Multiview's add does (Swift twin, same name): an Add setup, so the setup's password is kept
         * and the connected event carries the session and the record with the camera's own Wi-Fi and
         * the setup, the setup preferred. A sighting that is already a saved camera ([NearbyCamera.savedID])
         * adds the setup to [saved], its record, so its camera Wi-Fi, other setups and serial stay (a
         * Wi-Fi setup takes the place of its earlier Wi-Fi setup, a hotspot of its hotspot, as Add
         * setup does); null without that record, since a record made from the sighting would replace
         * it. An unsaved sighting gets a record made from it, saved once the camera starts to move.
         * Hardware-untested.
         */
        fun target(nearby: NearbyCamera, onto: LunaStationNetwork, saved: SavedCamera? = null): ConnectTarget? {
            val id = nearby.savedID ?: nearby.id
            val camera = when {
                saved != null -> saved.takeIf { it.id == id } ?: return null
                nearby.savedID != null -> return null
                else -> SavedCamera(id = id, integration = LunaCameraSession.INTEGRATION, advertisedName = nearby.name, model = nearby.model)
            }
            return ConnectTarget.AddRoute(
                camera,
                RouteDraft(if (onto.hotspot) RouteKind.PHONE_HOTSPOT else RouteKind.INFRASTRUCTURE_NETWORK, onto.ssid, onto.password),
            )
        }

        /** A camera id as the backend reaches it: the peripheral's Bluetooth address, uppercase as Android takes it. */
        private val BLUETOOTH_ADDRESS = Regex("^([0-9A-F]{2}:){5}[0-9A-F]{2}$")

        /** Backend phases past authorization: the camera is about to be asked onto the network, or is reached there. */
        private val MOVING_PHASES = setOf(ConnectionPhase.JOINING_WIFI, ConnectionPhase.OPENING_DATALINK, ConnectionPhase.LIVE)
    }

    /**
     * Connects [nearby] straight onto [onto]: [connect] with [target]. A saved camera's sighting
     * without its record fails at once, before anything is saved or dialled.
     */
    fun connect(nearby: NearbyCamera, onto: LunaStationNetwork, saved: SavedCamera? = null): Flow<ConnectionEvent> =
        target(nearby, onto, saved)?.let { connect(it) } ?: flowOf(
            ConnectionEvent.Failed(LunaFailures.failure(
                ConnectionFailure.Reason.Other, "route.saved-record-missing",
                "This camera is already saved. Add the setup to its saved record.",
            )),
        )

    override fun discover(mode: DiscoveryMode): Flow<List<NearbyCamera>> {
        if (mode !in discoveryModes) return emptyFlow()
        return flow {
            if (listening++ == 0) port.startScan()
            try {
                emitAll(port.found.map { cameras -> cameras.map { NearbyCamera(it.id, name = it.advertisedName, model = it.modelName, routes = setOf(RouteKind.CAMERA_ACCESS_POINT)) } })
            } finally {
                if (--listening == 0) port.stopScan()
            }
        }
    }

    /**
     * Discovery runs unless the scan itself is blocked (Bluetooth off, permission denied, scanner
     * refused), so the pages show no scanning status then; a failed connect leaves it running
     * (IA-336, Swift `discoveryFailure`).
     */
    override val discoveryRunning: Flow<Boolean> = port.scanBlocked.map { !it }.distinctUntilChanged()

    override fun connect(target: ConnectTarget): Flow<ConnectionEvent> = channelFlow {
        val previous = port.attempt
        val attempt = ConnectionAttemptID()
        pendingDial = attempt
        fun canDial() = pendingDial == attempt && port.attempt === previous
        val unsupported = LunaFailures.failure(ConnectionFailure.Reason.Unsupported, "route.unsupported", "This setup cannot be added.")
        val cameraID = when (target) {
            is ConnectTarget.Saved -> target.camera.id
            is ConnectTarget.Nearby -> target.camera.id
            is ConnectTarget.AddRoute -> target.camera.id
        }
        var route: SavedRoute? = null
        var lunaRoute: LunaRoute = LunaRoute.CameraWiFi(restoreAccessPoint = false)
        // A record made from a sighting, saved once the camera starts to move.
        var saveOnMove: SavedCamera? = null
        when (target) {
            is ConnectTarget.Nearby -> Unit
            is ConnectTarget.Saved -> {
                route = target.camera.routes.firstOrNull { it.id == target.route }
                val saved = route
                if (saved != null && StationRoutes.moves(saved.kind)) {
                    val hotspot = saved.kind == RouteKind.PHONE_HOTSPOT
                    val network = saved.network
                    val password = network?.let { port.stationPassword(it, hotspot) }
                    if (!canDial()) return@channelFlow
                    if (network == null || password == null) {
                        val missing = LunaFailures.failure(
                            ConnectionFailure.Reason.Other, "station.password-missing",
                            "This phone has no password for this setup. Edit the setup to enter it again.", CorePhase.JOINING_NETWORK,
                        )
                        send(ConnectionEvent.Failed(StationRoutes.withRouteActions(missing, saved, target.camera)))
                        return@channelFlow
                    }
                    lunaRoute = LunaRoute.Station(LunaStationNetwork(network, password, hotspot))
                    saveRecord(StationRoutes.stamping(target.camera, saved.kind))
                } else {
                    lunaRoute = LunaRoute.CameraWiFi(restoreAccessPoint = StationRoutes.mayBeInStationRole(target.camera))
                }
            }
            is ConnectTarget.AddRoute -> {
                val added = StationRoutes.route(target.draft)
                val network = added?.network
                if (added == null || network == null) {
                    send(ConnectionEvent.Failed(unsupported))
                    return@channelFlow
                }
                val hotspot = added.kind == RouteKind.PHONE_HOTSPOT
                val password = target.draft.secret ?: port.stationPassword(network, hotspot) ?: ""
                val station = LunaStationNetwork(network, password, hotspot)
                route = added
                lunaRoute = LunaRoute.Station(station)
                port.saveStation(station)
                if (!canDial()) return@channelFlow
                val remembered = StationRoutes.stamping(StationRoutes.adding(added, target.camera), added.kind)
                // Every record this integration saves has the camera's own Wi-Fi route, so one without
                // routes was made from a sighting: it is saved once the camera moves.
                if (target.camera.routes.isEmpty()) saveOnMove = remembered else saveRecord(remembered)
            }
        }
        val moving = route?.let { StationRoutes.moves(it.kind) } == true
        val usedRoute = route
        // Wait briefly for a saved camera to advertise. Bluetooth wakes its access point.
        if (!canDial()) return@channelFlow
        if (!moving && target is ConnectTarget.Saved && port.hasSavedWiFi(cameraID) && !port.hasSeen(cameraID)) {
            if (!canDial()) return@channelFlow
            progress(attempt, ConnectionPhase.SCANNING, usedRoute)?.let { send(it) }
            // A radio that cannot scan still has the saved Wi-Fi route (the baseline did the same).
            // The grace holds the scan like a listener, so a discovery page closing meanwhile
            // cannot stop it; a cancelled grace stops the scan unless a listener still wants it.
            listening++
            val _ = runCatching { port.startScan() }
            var waited = false
            try {
                val deadline = now() + SIGHTING_GRACE_MS
                while (!port.hasSeen(cameraID) && now() < deadline) {
                    if (!canDial()) return@channelFlow
                    sleep(SIGHTING_STEP_MS)
                }
                waited = canDial()
            } finally {
                if (--listening == 0 && !waited) port.stopScan()
            }
        }
        // Discovery has no transport yet. It must not replace a more recent selection
        // or a recovery dial that already acquired this backend.
        if (!canDial()) return@channelFlow
        pendingDial = null
        val selected = (target as? ConnectTarget.Saved)?.camera ?: (target as? ConnectTarget.AddRoute)?.camera
        val expectedSerial = selected?.device?.takeUnless { it.isProvisional }?.value
        port.disconnect()
        val session = port.openSession()
        port.connect(cameraID, lunaRoute, expectedSerial)
        val job = port.attempt
        val outcome = CompletableDeferred<ConnectionEvent?>()
        var last: ConnectionEvent.Progress? = null
        val savedOnMove = {
            saveOnMove?.let {
                saveOnMove = null
                saveRecord(it)
            }
        }
        val watcher = launch {
            port.phase.collect { phase ->
                if (port.attempt !== job) return@collect
                if (moving && phase in MOVING_PHASES) { val _ = savedOnMove() }
                if (phase == ConnectionPhase.LIVE && job?.isActive == true && port.attempt === job) {
                    if (expectedSerial != null && port.connectedSerial != expectedSerial) {
                        outcome.complete(ConnectionEvent.Failed(LunaDeviceIdentity.wrongCamera))
                        port.disconnect()
                        return@collect
                    }
                    val media = port.mediaService(session.id)?.takeIf { it.sessionID == session.id }
                    val services = media?.let { CameraServices().plus(CameraMediaService::class, it) }
                        ?: CameraServices()
                    outcome.complete(ConnectionEvent.Connected(ConnectedCamera(record(target, usedRoute), session, services)))
                    return@collect
                }
                val progress = progress(attempt, phase, usedRoute) ?: return@collect
                if (progress != last) {
                    last = progress
                    send(progress)
                }
            }
        }
        // A setup's live text is the card's caption while it moves and finds the camera.
        val notes = if (!moving) null else launch {
            port.stationNote.collect {
                if (port.attempt !== job) return@collect
                val progress = progress(attempt, port.phase.value, usedRoute) ?: return@collect
                if (progress != last) {
                    last = progress
                    send(progress)
                }
            }
        }
        val ender = launch {
            job?.join()
            // A failure saves nothing: the record is saved only once the camera starts to move (the
            // watcher's moving phase), as Swift does. The network check and the credential read fail
            // on the network step too, before the camera moves.
            val failure = port.failureDetail.value ?: LunaFailures.connect(port.phase.value)
            outcome.complete(
                if (job == null || job.isCancelled || port.attempt !== job) null else ConnectionEvent.Failed(
                    StationRoutes.withRouteActions(failure, usedRoute, selected),
                ),
            )
        }
        try {
            outcome.await()?.let { send(it) }
        } finally {
            watcher.cancel()
            notes?.cancel()
            ender.cancel()
            // The consumer stopped listening before an outcome: cancel the attempt.
            if (!outcome.isCompleted && port.attempt === job) port.disconnect()
        }
    }

    override suspend fun forget(camera: SavedCamera) {
        port.forget(camera.id)
    }

    /**
     * One try at asking [camera] back onto its own Wi-Fi over Bluetooth, as Multiview's close does
     * for every camera it moved onto a shared network (Swift twin, same name). One backend, one
     * link: an attempt in flight ends first. Nothing but the Wi-Fi role is asked, so no recording
     * is stopped, and the phone joins no network. A deferred result may be tried again
     * ([LunaAccessPointReturn.retrying]); the caller keeps the camera in its cleanup record until one
     * returns. Throws only cancellation. Hardware-untested.
     */
    suspend fun returnToAccessPoint(camera: SavedCamera): LunaAccessPointReturn {
        // A record whose id is no Bluetooth address is no Luna this backend can reach (Swift: no UUID).
        if (!BLUETOOTH_ADDRESS.matches(camera.id)) return LunaAccessPointReturn.Failed(LunaAccessPointReturn.unsupported)
        pendingDial = null
        port.disconnect()
        return port.returnToAccessPoint(camera.id)
    }

    /** The connect card's step, prompt and note for a backend phase; `null` for idle and failed. */
    private fun progress(attempt: ConnectionAttemptID, phase: ConnectionPhase, route: SavedRoute?): ConnectionEvent.Progress? {
        val corePhase = LunaFailures.corePhase(phase) ?: return null
        val moving = route?.let { StationRoutes.moves(it.kind) } == true
        // A setup's step titles already say where the camera is going; its live text is the caption.
        val setupNote = if (moving) port.stationNote.value else null
        val (step, prompt, note) = when (phase) {
            ConnectionPhase.SCANNING -> Triple(0, null, "Looking for the camera")
            ConnectionPhase.AWAITING_APPROVAL -> Triple(0, ConnectionPrompt.ApproveOnCamera(APPROVE), null)
            // The Wi-Fi step's caption is its phase, as the app has always shown it.
            ConnectionPhase.READING_WIFI_CREDS -> Triple(1, null, if (moving) setupNote else "Reading Wi-Fi credentials…")
            ConnectionPhase.JOINING_WIFI -> Triple(1, null, if (moving) setupNote else "Joining camera Wi-Fi…")
            ConnectionPhase.OPENING_DATALINK -> Triple(2, null, setupNote)
            ConnectionPhase.LIVE -> Triple(3, null, null)
            else -> Triple(0, null, null)
        }
        return ConnectionEvent.Progress(ConnectionProgress(attempt, corePhase, StationRoutes.steps(route), step, note), prompt)
    }

    /**
     * The saved record after a connect: an added setup in place, the camera Wi-Fi the Bluetooth read
     * named (on a setup too: it is read before the move), the route it used as preferred, the time.
     */
    private fun record(target: ConnectTarget, route: SavedRoute?): SavedCamera {
        var base = when (target) {
            is ConnectTarget.Saved -> target.camera
            is ConnectTarget.AddRoute -> target.camera
            is ConnectTarget.Nearby -> SavedCamera(
                id = target.camera.savedID ?: target.camera.id, integration = id,
                advertisedName = target.camera.name, model = target.camera.model,
            )
        }
        if (target is ConnectTarget.AddRoute && route != null) base = StationRoutes.adding(route, base)
        // The sighting could not say which body it is; the connection read it.
        port.connectedModel?.let { base = base.copy(model = it.reportedName) }
        port.connectedSerial?.takeIf { it.isNotBlank() }?.let {
            base = base.copy(device = CameraDeviceID.durable(it, id))
        }
        val network = port.joinedSSID.value
        val index = base.routes.indexOfFirst { it.kind == RouteKind.CAMERA_ACCESS_POINT }
        val routes = if (index >= 0) {
            base.routes.mapIndexed { i, saved -> if (i == index && network != null) saved.copy(network = network) else saved }
        } else {
            listOf(SavedRoute(key = "ap", kind = RouteKind.CAMERA_ACCESS_POINT, network = network, bluetooth = true)) + base.routes
        }
        // The connect leaves the camera in the role of the route it used.
        val used = route?.takeIf { StationRoutes.moves(it.kind) }?.let { moved -> routes.firstOrNull { it.key == moved.key } }
            ?: routes.first { it.kind == RouteKind.CAMERA_ACCESS_POINT }
        return base.copy(routes = routes, preferredRoute = used.id, lastConnected = now(), extras = base.extras - "lastSetup")
    }
}
