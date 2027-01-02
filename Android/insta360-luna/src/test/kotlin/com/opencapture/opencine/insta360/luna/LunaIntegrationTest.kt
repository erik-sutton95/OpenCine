package com.opencapture.opencine.insta360.luna

import com.opencapture.opencine.core.CameraDeviceID
import com.opencapture.opencine.core.CameraSession
import com.opencapture.opencine.core.CameraSessionID
import com.opencapture.opencine.media.CameraMediaService
import com.opencapture.opencine.media.CameraMediaBrowse
import com.opencapture.opencine.core.ConnectTarget
import com.opencapture.opencine.core.ConnectionEvent
import com.opencapture.opencine.core.ConnectionFailure
import com.opencapture.opencine.core.ConnectionPhase as CorePhase
import com.opencapture.opencine.core.ConnectionPrompt
import com.opencapture.opencine.core.DiscoveryMode
import com.opencapture.opencine.core.NearbyCamera
import com.opencapture.opencine.core.RecoveryAction
import com.opencapture.opencine.core.RouteDraft
import com.opencapture.opencine.core.RouteKind
import com.opencapture.opencine.core.SavedCamera
import com.opencapture.opencine.core.SavedRoute
import com.opencapture.opencine.core.testing.FakeCameraSession
import com.opencapture.opencine.core.testing.lunaLike
import com.opencapture.opencine.insta360.shell.CameraIdentity
import com.opencapture.opencine.insta360.shell.ConnectionPhase
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** A scripted Luna backend (Swift `FakeLunaPort`): one connect at a time, finished by the test. */
private class FakeLunaPort(private val scope: CoroutineScope) : LunaConnectPort {
    override val phase = MutableStateFlow(ConnectionPhase.IDLE)
    override val found = MutableStateFlow<List<CameraIdentity>>(emptyList())
    override val joinedSSID = MutableStateFlow<String?>(null)
    override val failureDetail = MutableStateFlow<ConnectionFailure?>(null)
    override val scanBlocked = MutableStateFlow(false)
    override var attempt: Job? = null
    /** The body the connection identified, as the backend reads it over Bluetooth. */
    override var connectedModel: LunaModel? = null
    override var connectedSerial: String? = null
    var scans = 0
    var scanStops = 0
    val connects = mutableListOf<String>()
    /** The route of every connect, in order. */
    val routes = mutableListOf<LunaRoute>()
    /** Wi-Fi and hotspot passwords the backend keeps. */
    val stations = mutableListOf<LunaStationNetwork>()
    override val stationNote = MutableStateFlow<String?>(null)
    /** Whether the most recent connect started after the camera had advertised. */
    var connectSawSighting: Boolean? = null
    var disconnects = 0
    var makeMediaService: ((CameraSessionID) -> CameraMediaService?)? = null
    val forgotten = mutableListOf<String>()
    val seen = mutableSetOf<String>()
    val savedWiFi = mutableSetOf<String>()
    private var outcome: CompletableDeferred<ConnectionFailure?>? = null

    override fun startScan() { scans += 1 }
    override fun stopScan() { scanStops += 1 }
    override fun hasSeen(id: String): Boolean = id in seen
    override suspend fun hasSavedWiFi(id: String): Boolean = id in savedWiFi
    override fun connect(id: String) = connect(id, LunaRoute.CameraWiFi())
    override suspend fun stationPassword(network: String, hotspot: Boolean): String? =
        stations.lastOrNull { it.ssid == network && it.hotspot == hotspot }?.password
    override suspend fun saveStation(network: LunaStationNetwork) {
        stations.removeAll { it.ssid == network.ssid && it.hotspot == network.hotspot }
        stations += network
    }
    override fun connect(id: String, route: LunaRoute) {
        routes += route
        connects += id
        connectSawSighting = id in seen
        val done = CompletableDeferred<ConnectionFailure?>()
        outcome = done
        attempt = scope.launch {
            failureDetail.value = null
            val failure = done.await()
            if (failure != null) {
                failureDetail.value = failure
                phase.value = ConnectionPhase.FAILED
            } else {
                phase.value = ConnectionPhase.LIVE
                awaitCancellation()
            }
        }
    }
    fun goLive() { outcome?.complete(null) }
    fun fail(failure: ConnectionFailure) { outcome?.complete(failure) }
    override fun disconnect() {
        disconnects += 1
        attempt?.cancel()
        phase.value = ConnectionPhase.IDLE
    }
    override fun openSession(): CameraSession = FakeCameraSession.lunaLike()
    override fun mediaService(session: CameraSessionID): CameraMediaService? = makeMediaService?.invoke(session)
    override suspend fun forget(id: String) { forgotten += id }
    /** What the next returns to the access point answer, in order; returned once empty. */
    val accessPointReturns = ArrayDeque<LunaAccessPointReturn>()
    /** Every camera asked back onto its own access point, in order. */
    val returns = mutableListOf<String>()
    override suspend fun returnToAccessPoint(id: String): LunaAccessPointReturn {
        disconnect()
        returns += id
        return accessPointReturns.removeFirstOrNull() ?: LunaAccessPointReturn.Returned
    }
}

/** Swift suite `LunaIntegrationTests`, same method names. */
@OptIn(ExperimentalCoroutinesApi::class)
class LunaIntegrationTest {
    private val camera = "AA:BB:CC:DD:EE:01"
    /** A Luna advertises no model: the backend names every sighting after the family. */
    private val sighting = NearbyCamera(camera, name = "Luna 1A2B", model = LunaModel.FAMILY_REPORTED_NAME, routes = setOf(RouteKind.CAMERA_ACCESS_POINT))

    private fun TestScope.setup(): Pair<FakeLunaPort, LunaIntegration> {
        val port = FakeLunaPort(backgroundScope)
        return port to LunaIntegration(port, now = { 1_759_307_200_000 })
    }

    private fun TestScope.collect(events: Flow<ConnectionEvent>): MutableList<ConnectionEvent> {
        val seen = mutableListOf<ConnectionEvent>()
        backgroundScope.launch(start = CoroutineStart.UNDISPATCHED) { events.collect { seen += it } }
        return seen
    }

    @Test fun actualConnectionRegistersMediaByProtocolTypeAndRejectsWrongSession() = runTest {
        for (matching in listOf(true, false)) {
            val (port, luna) = setup()
            port.makeMediaService = { session -> object : CameraMediaService {
                override val sessionID = if (matching) session else CameraSessionID()
                override suspend fun openBrowse(): CameraMediaBrowse = error("No browse requested")
            } }
            val events = collect(luna.connect(ConnectTarget.Nearby(sighting)))
            runCurrent(); port.goLive(); runCurrent()
            val camera = assertIs<ConnectionEvent.Connected>(events.last()).camera
            assertEquals(matching, camera.services.get<CameraMediaService>() != null)
            port.disconnect()
        }
    }

    /** II-202: the baseline scanned for a few seconds and connected over Bluetooth when the camera
     * advertised; only then did it dial saved Wi-Fi. The shared model dialled saved Wi-Fi at once. */
    @Test
    fun aSavedReconnectWaitsForTheBluetoothAdvertBeforeSavedWiFi() = runTest {
        val port = FakeLunaPort(backgroundScope)
        val luna = LunaIntegration(port, now = { testScheduler.currentTime })
        port.savedWiFi += camera
        val ap = SavedRoute(key = "ap", kind = RouteKind.CAMERA_ACCESS_POINT, network = "LUNA-1A2B", bluetooth = true)
        val saved = SavedCamera(
            id = camera, integration = luna.id, advertisedName = "Luna 1A2B", model = "Insta360 Luna Ultra",
            routes = listOf(ap), preferredRoute = ap.id,
        )
        val events = collect(luna.connect(ConnectTarget.Saved(saved, ap.id)))
        runCurrent()
        // The grace is running: no Wi-Fi dial yet, and the card says it is looking.
        assertEquals(0, port.connects.size)
        assertTrue(port.scans >= 1)
        assertTrue(events.filterIsInstance<ConnectionEvent.Progress>().any { it.progress.note == "Looking for the camera" })
        // The camera now advertises: Bluetooth is the route the backend takes.
        port.seen += camera
        port.found.value = listOf(CameraIdentity(camera, "Luna 1A2B", LunaModel.FAMILY_REPORTED_NAME))
        advanceTimeBy(LunaIntegration.SIGHTING_STEP_MS)
        runCurrent()
        assertEquals(listOf(camera), port.connects)
        assertEquals(true, port.connectSawSighting, "the advert chose the Bluetooth bootstrap")
        val phases = events.filterIsInstance<ConnectionEvent.Progress>().map { it.progress.phase }
        assertTrue(CorePhase.JOINING_NETWORK !in phases, "saved Wi-Fi is not dialled before the advert")
    }

    private fun TestScope.savedGrace(): Pair<FakeLunaPort, Pair<LunaIntegration, ConnectTarget>> {
        val port = FakeLunaPort(backgroundScope)
        val luna = LunaIntegration(port, now = { testScheduler.currentTime })
        port.savedWiFi += camera
        val ap = SavedRoute(key = "ap", kind = RouteKind.CAMERA_ACCESS_POINT, network = "LUNA-1A2B", bluetooth = true)
        val saved = SavedCamera(
            id = camera, integration = luna.id, advertisedName = "Luna 1A2B", model = "Insta360 Luna Ultra",
            routes = listOf(ap), preferredRoute = ap.id,
        )
        return port to (luna to ConnectTarget.Saved(saved, ap.id))
    }

    @Test
    fun aLateSightingCannotReplaceANewerConnection() = runTest {
        val (port, pair) = savedGrace()
        val (luna, target) = pair
        val older = collect(luna.connect(target))
        runCurrent()
        val newer = collect(luna.connect(ConnectTarget.Nearby(sighting)))
        runCurrent()
        val dial = port.attempt
        port.goLive()
        runCurrent()
        assertIs<ConnectionEvent.Connected>(newer.last())
        port.seen += camera
        advanceTimeBy(LunaIntegration.SIGHTING_STEP_MS)
        runCurrent()
        assertTrue(dial?.isActive == true)
        assertTrue(older.none { it is ConnectionEvent.Connected || it is ConnectionEvent.Failed })
    }

    @Test
    fun aCancelledSightingGraceStopsTheScanItStarted() = runTest {
        val (port, pair) = savedGrace()
        val (luna, target) = pair
        val attempt = backgroundScope.launch(start = CoroutineStart.UNDISPATCHED) { luna.connect(target).collect {} }
        runCurrent()
        assertEquals(1, port.scans); assertEquals(0, port.connects.size)
        attempt.cancel(); runCurrent()
        assertEquals(1, port.scanStops, "a cancelled grace must not leave the Bluetooth scan running")
    }

    @Test
    fun theSightingGraceKeepsTheScanWhenTheLastListenerLeaves() = runTest {
        val (port, pair) = savedGrace()
        val (luna, target) = pair
        val listening = backgroundScope.launch(start = CoroutineStart.UNDISPATCHED) { luna.discover(DiscoveryMode.PASSIVE).collect {} }
        backgroundScope.launch(start = CoroutineStart.UNDISPATCHED) { luna.connect(target).collect {} }
        runCurrent()
        listening.cancel(); runCurrent()
        assertEquals(0, port.scanStops, "the grace still needs the scan after the last listener leaves")
    }

    @Test
    fun discoveryListensPassivelyOverBluetooth() = runTest {
        val (port, luna) = setup()
        assertEquals(setOf(DiscoveryMode.PASSIVE), luna.discoveryModes)
        assertTrue(luna.discover(DiscoveryMode.ACTIVE).toList().isEmpty())
        val lists = mutableListOf<List<NearbyCamera>>()
        val job = backgroundScope.launch(start = CoroutineStart.UNDISPATCHED) { luna.discover(DiscoveryMode.PASSIVE).collect { lists += it } }
        port.found.value = listOf(CameraIdentity(camera, "Luna 1A2B", LunaModel.FAMILY_REPORTED_NAME))
        runCurrent()
        assertEquals(listOf(emptyList(), listOf(sighting)), lists)
        assertTrue(port.scans == 1 && port.connects.isEmpty(), "listening never connects")
        job.cancel()
        runCurrent()
        assertEquals(1, port.scanStops)
    }

    @Test
    fun discoveryRunningFollowsTheScanNotAFailedConnect() = runTest {
        val (port, luna) = setup()
        val running = mutableListOf<Boolean>()
        backgroundScope.launch(start = CoroutineStart.UNDISPATCHED) { luna.discoveryRunning.collect { running += it } }
        collect(luna.connect(ConnectTarget.Nearby(sighting)))
        runCurrent(); port.fail(LunaFailures.connect(ConnectionPhase.CONNECTING_GATT)); runCurrent()
        assertEquals(listOf(true), running, "a failed connect leaves the scan running")
        port.scanBlocked.value = true; runCurrent()
        assertEquals(listOf(true, false), running, "a blocked scan stops the scanning status")
        port.scanBlocked.value = false; runCurrent()
        assertEquals(listOf(true, false, true), running)
    }

    @Test
    fun phasesMapToProgressAndPrompts() = runTest {
        val (port, luna) = setup()
        val events = collect(luna.connect(ConnectTarget.Nearby(sighting)))
        runCurrent()
        for (phase in listOf(ConnectionPhase.CONNECTING_GATT, ConnectionPhase.AWAITING_APPROVAL, ConnectionPhase.JOINING_WIFI, ConnectionPhase.OPENING_DATALINK)) {
            if (phase == ConnectionPhase.JOINING_WIFI) port.joinedSSID.value = "LUNA-1A2B"
            port.phase.value = phase
            runCurrent()
        }
        port.goLive()
        runCurrent()
        val progress = events.filterIsInstance<ConnectionEvent.Progress>()
        assertTrue(progress.all { it.progress.steps == LunaIntegration.STEPS })
        // The Wi-Fi step reads its phase (main's caption).
        assertEquals(
            listOf("NEGOTIATING 0 - -", "AWAITING_APPROVAL 0 approve: Approve on the camera -",
                "JOINING_NETWORK 1 - Joining camera Wi-Fi…", "LINK 2 - -"),
            progress.map { "${it.progress.phase} ${it.progress.current} ${it.prompt?.let(::describe) ?: "-"} ${it.progress.note ?: "-"}" },
        )
        val saved = assertIs<ConnectionEvent.Connected>(events.last()).camera.saved
        assertTrue(saved.id == camera && saved.integration == luna.id && saved.lastConnected == 1_759_307_200_000)
        assertEquals(listOf(RouteKind.CAMERA_ACCESS_POINT), saved.routes.map { it.kind })
        assertTrue(saved.routes[0].network == "LUNA-1A2B" && saved.routes[0].bluetooth && saved.preferredRoute == saved.routes[0].id)
        assertNull(saved.device, "An unidentified session cannot invent a camera serial")
    }

    @Test
    fun aDifferentApprovedCameraCannotReplaceASavedIdentity() = runTest {
        for (serial in listOf("SN-B", null)) {
            val (port, luna) = setup()
            val saved = saved(luna, ap).copy(device = CameraDeviceID.durable("SN-A", luna.id))
            port.connectedSerial = serial
            val events = collect(luna.connect(ConnectTarget.Saved(saved, ap.id)))
            runCurrent()
            port.goLive()
            runCurrent()
            val failed = assertIs<ConnectionEvent.Failed>(events.last())
            assertEquals(ConnectionFailure.Reason.WrongCamera, failed.failure.reason)
            assertTrue(port.forgotten.isEmpty())
        }
    }

    @Test
    fun aSavedCameraKeepsItsRecord() = runTest {
        val (port, luna) = setup()
        val ap = SavedRoute(key = "ap", kind = RouteKind.CAMERA_ACCESS_POINT, network = "LUNA-OLD", bluetooth = true)
        val saved = SavedCamera(
            id = camera, integration = luna.id, name = "A cam", advertisedName = "Luna 1A2B", model = "Insta360 Luna Ultra",
            routes = listOf(ap), extras = mapOf("lastSetup" to "wifi"),
        )
        port.connectedSerial = "SN-LUNA"
        val events = collect(luna.connect(ConnectTarget.Saved(saved, ap.id)))
        runCurrent()
        assertEquals(listOf(camera), port.connects)
        port.goLive()
        runCurrent()
        val record = assertIs<ConnectionEvent.Connected>(events.last()).camera.saved
        assertEquals(CameraDeviceID.durable("SN-LUNA", luna.id), record.device)
        // Camera Wi-Fi leaves the camera on its own access point, so the legacy move marker goes.
        assertTrue(record.name == "A cam" && record.routes == listOf(ap) && record.extras.isEmpty())
        assertEquals(listOf<LunaRoute>(LunaRoute.CameraWiFi(restoreAccessPoint = true)), port.routes, "main's lastSetup may have moved it")
    }

    // Wi-Fi and hotspot setups (station mode).

    private fun station(ssid: String, password: String, hotspot: Boolean = false): LunaRoute =
        LunaRoute.Station(LunaStationNetwork(ssid, password, hotspot))

    private val ap = SavedRoute(key = "ap", kind = RouteKind.CAMERA_ACCESS_POINT, network = "LUNA-1A2B", bluetooth = true)

    private fun saved(luna: LunaIntegration, vararg routes: SavedRoute, preferred: SavedRoute? = routes.firstOrNull()) = SavedCamera(
        id = camera, integration = luna.id, advertisedName = "Luna 1A2B", model = "Insta360 Luna Ultra",
        routes = routes.toList(), preferredRoute = preferred?.id,
    )

    @Test
    fun theLunaOffersWiFiAndHotspotSetups() = runTest {
        val (_, luna) = setup()
        for (profile in luna.profiles) {
            assertEquals(setOf(RouteKind.INFRASTRUCTURE_NETWORK, RouteKind.PHONE_HOTSPOT), profile.addableRoutes)
            assertEquals(setOf(RouteKind.CAMERA_ACCESS_POINT, RouteKind.INFRASTRUCTURE_NETWORK, RouteKind.PHONE_HOTSPOT), profile.routes)
        }
    }

    /**
     * Each supported body has its own profile; the saved camera is named after the body the
     * connection identified, not the sighting's family name. Swift mirror, same name.
     */
    @Test
    fun aConnectedCameraIsSavedAsTheBodyItReported() = runTest {
        val profiles = setup().second.profiles
        assertEquals(listOf("Luna Ultra", "Luna Pro"), profiles.map { it.title })
        assertEquals(listOf("com.opencapture.insta360.luna.luna-ultra", "com.opencapture.insta360.luna.luna-pro"), profiles.map { it.id })
        for (model in LunaModel.supported + listOf(null)) {
            val (port, luna) = setup()
            port.connectedModel = model
            val events = collect(luna.connect(ConnectTarget.Nearby(sighting)))
            runCurrent(); port.goLive(); runCurrent()
            val saved = assertIs<ConnectionEvent.Connected>(events.last()).camera.saved
            // A port that cannot identify the body keeps the sighting's family name.
            assertEquals(model?.reportedName ?: LunaModel.FAMILY_REPORTED_NAME, saved.model)
            port.disconnect()
        }
    }

    /** Add setup › Wi-Fi: the camera moves onto the network over Bluetooth, the password is kept for
     *  later connects, the record remembers the move before it happens, and the new setup becomes
     *  the camera's preferred route once live. */
    @Test
    fun addingAWiFiSetupMovesTheCameraAndSavesTheSetup() = runTest {
        val (port, luna) = setup()
        val stamped = mutableListOf<SavedCamera>()
        luna.saveRecord = { stamped += it }
        val events = collect(luna.connect(ConnectTarget.AddRoute(saved(luna, ap), RouteDraft(RouteKind.INFRASTRUCTURE_NETWORK, "Studio", "synthetic1"))))
        runCurrent()
        assertEquals(listOf(station("Studio", "synthetic1")), port.routes)
        assertEquals("synthetic1", port.stationPassword("Studio", hotspot = false))
        val remembered = stamped.last()
        val wifi = remembered.routes.first { it.kind == RouteKind.INFRASTRUCTURE_NETWORK }
        assertTrue(wifi.key == "wifi" && wifi.network == "Studio" && wifi.bluetooth)
        assertEquals(wifi.id, remembered.preferredRoute, "remembered before the camera moves")
        port.phase.value = ConnectionPhase.JOINING_WIFI
        port.stationNote.value = "Moving the camera to “Studio”…"
        runCurrent()
        port.phase.value = ConnectionPhase.OPENING_DATALINK
        runCurrent()
        port.goLive()
        runCurrent()
        val progress = events.filterIsInstance<ConnectionEvent.Progress>()
        assertTrue(progress.all { it.progress.steps[1].title == "Moving the camera to Studio" })
        assertEquals("Finding the camera", progress.first().progress.steps[2].title)
        assertTrue(progress.none { it.progress.note == "Joining camera Wi-Fi…" }, "the camera moves; the phone joins nothing of the camera's")
        assertTrue(progress.any { it.progress.note == "Moving the camera to “Studio”…" }, "the setup's live text is the caption")
        val live = assertIs<ConnectionEvent.Connected>(events.last()).camera.saved
        assertEquals(listOf(RouteKind.CAMERA_ACCESS_POINT, RouteKind.INFRASTRUCTURE_NETWORK), live.routes.map { it.kind })
        assertTrue(live.preferredRoute == live.routes[1].id && live.routes[0].network == "LUNA-1A2B")
    }

    @Test
    fun aHotspotSetupMovesTheCameraOntoThisPhonesHotspot() = runTest {
        val (port, luna) = setup()
        val bare = SavedCamera(id = camera, integration = luna.id, advertisedName = "", model = "")
        val events = collect(luna.connect(ConnectTarget.AddRoute(bare, RouteDraft(RouteKind.PHONE_HOTSPOT, "Rig iPhone", "synthetic2"))))
        runCurrent()
        assertEquals(listOf(station("Rig iPhone", "synthetic2", hotspot = true)), port.routes)
        port.goLive()
        runCurrent()
        val record = assertIs<ConnectionEvent.Connected>(events.last()).camera.saved
        val hotspot = record.routes.first { it.kind == RouteKind.PHONE_HOTSPOT }
        assertTrue(hotspot.key == "hotspot" && record.preferredRoute == hotspot.id)
    }

    @Test
    fun aSetupThatCannotBeAddedNeverDialsTheCamera() = runTest {
        val (port, luna) = setup()
        val bare = SavedCamera(id = camera, integration = luna.id, advertisedName = "", model = "")
        for (draft in listOf(RouteDraft(RouteKind.USB), RouteDraft(RouteKind.INFRASTRUCTURE_NETWORK))) {
            val events = luna.connect(ConnectTarget.AddRoute(bare, draft)).toList()
            assertEquals(ConnectionFailure.Reason.Unsupported, assertIs<ConnectionEvent.Failed>(events.single()).failure.reason)
        }
        assertTrue(port.connects.isEmpty())
    }

    /** A saved Wi-Fi setup connects again with the password saved when it was added. */
    @Test
    fun aSavedWiFiSetupReconnectsWithItsSavedPassword() = runTest {
        val (port, luna) = setup()
        port.saveStation(LunaStationNetwork("Studio", "synthetic1", hotspot = false))
        val wifi = SavedRoute(key = "wifi", kind = RouteKind.INFRASTRUCTURE_NETWORK, network = "Studio", bluetooth = true)
        val camera = saved(luna, ap, wifi, preferred = ap)
        val events = collect(luna.connect(ConnectTarget.Saved(camera, wifi.id)))
        runCurrent()
        assertEquals(listOf(station("Studio", "synthetic1")), port.routes)
        port.goLive()
        runCurrent()
        val record = assertIs<ConnectionEvent.Connected>(events.last()).camera.saved
        assertTrue(record.routes == listOf(ap, wifi) && record.preferredRoute == wifi.id)
    }

    /** A setup whose password this phone does not hold (a record from an older build) is no dead
     *  chip and never dials: it asks for the setup again or offers the camera's own Wi-Fi. */
    @Test
    fun aSetupWithoutItsPasswordAsksToEditIt() = runTest {
        val (port, luna) = setup()
        val hotspot = SavedRoute(key = "hotspot", kind = RouteKind.PHONE_HOTSPOT, network = "Rig iPhone")
        val events = luna.connect(ConnectTarget.Saved(saved(luna, ap, hotspot, preferred = hotspot), hotspot.id)).toList()
        val failed = assertIs<ConnectionEvent.Failed>(events.single()).failure
        assertEquals("Couldn’t connect over Rig iPhone", failed.title)
        assertEquals(listOf(RecoveryAction.EditRoute(hotspot.id), RecoveryAction.Retry, RecoveryAction.UseRoute(ap.id)), failed.actions)
        assertTrue(port.connects.isEmpty())
    }

    @Test
    fun aFailedSetupOffersEditingItAndTheCameraWiFi() = runTest {
        val (port, luna) = setup()
        val events = collect(luna.connect(ConnectTarget.AddRoute(saved(luna, ap), RouteDraft(RouteKind.INFRASTRUCTURE_NETWORK, "Studio", "wrongpass"))))
        runCurrent()
        port.fail(LunaFailures.failure(ConnectionFailure.Reason.JoinFailed, "station.wrong-password", "The camera could not join “Studio”. Check the password.", CorePhase.JOINING_NETWORK))
        runCurrent()
        val failed = assertIs<ConnectionEvent.Failed>(events.last()).failure
        assertEquals("Couldn’t connect over Studio", failed.title)
        assertEquals("The camera could not join “Studio”. Check the password.", failed.message)
        assertIs<RecoveryAction.EditRoute>(failed.actions.first())
        assertEquals(RecoveryAction.UseRoute(ap.id), failed.actions.last())
    }

    /** After a setup moved the camera, its own Wi-Fi asks it back to its access point first, and once
     *  live the camera Wi-Fi is preferred again. */
    @Test
    fun cameraWiFiAfterASetupRestoresTheAccessPoint() = runTest {
        val (port, luna) = setup()
        val wifi = SavedRoute(key = "wifi", kind = RouteKind.INFRASTRUCTURE_NETWORK, network = "Studio", bluetooth = true)
        val events = collect(luna.connect(ConnectTarget.Saved(saved(luna, ap, wifi, preferred = wifi), ap.id)))
        runCurrent()
        assertEquals(listOf<LunaRoute>(LunaRoute.CameraWiFi(restoreAccessPoint = true)), port.routes)
        port.goLive()
        runCurrent()
        assertEquals(ap.id, assertIs<ConnectionEvent.Connected>(events.last()).camera.saved.preferredRoute)
        port.disconnect()
        collect(luna.connect(ConnectTarget.Nearby(sighting)))
        runCurrent()
        assertEquals(LunaRoute.CameraWiFi(restoreAccessPoint = false), port.routes.last(), "a camera never moved stays put")
    }

    @Test
    fun typedFailuresKeepTheirCopy() = runTest {
        // The backend's copy, now typed at the site that chooses it.
        val copy = mapOf(
            ConnectionPhase.AWAITING_APPROVAL to "Camera approval was not completed. Wake Luna and accept the connection on its screen.",
            ConnectionPhase.JOINING_WIFI to "Could not join Luna Wi-Fi. Keep the camera awake and accept Android's Wi-Fi connection request.",
            ConnectionPhase.LIVE to "The camera feed disconnected. Wake Luna and tap Retry.",
            ConnectionPhase.OPENING_DATALINK to "The camera Wi-Fi connected, but live view did not start. Close the Insta360 app and try again.",
            ConnectionPhase.CONNECTING_GATT to "Could not connect to Luna. Keep it awake, close the Insta360 app, and try again.",
        )
        for ((phase, message) in copy) assertEquals(message, LunaFailures.connect(phase).message)
        assertEquals(ConnectionFailure.Reason.NotApproved, LunaFailures.connect(ConnectionPhase.AWAITING_APPROVAL).reason)
        assertEquals(ConnectionFailure.Reason.JoinFailed, LunaFailures.connect(ConnectionPhase.JOINING_WIFI).reason)
        assertEquals("com.opencapture.insta360.luna.approval.incomplete", LunaFailures.connect(ConnectionPhase.AWAITING_APPROVAL).code)
        // Device cell 7d: a camera that is off is named as missing, not as a busy camera.
        val missing = LunaFailures.connect(ConnectionPhase.CONNECTING_GATT, advertising = false)
        assertEquals(ConnectionFailure.Reason.NotFound, missing.reason)
        assertEquals("The camera did not answer. Make sure it is turned on and nearby, then try again.", missing.message)
        assertEquals("com.opencapture.insta360.luna.bluetooth.camera-missing", missing.code)
        assertEquals(ConnectionFailure.Reason.Other, LunaFailures.connect(ConnectionPhase.CONNECTING_GATT, advertising = true).reason)
        assertEquals("Allow Nearby devices and location access to discover your camera.", LunaFailures.discoveryDenied.message)
        assertEquals(listOf(RecoveryAction.OpenSettings, RecoveryAction.Retry), LunaFailures.discoveryDenied.actions)
        assertEquals("Bluetooth scanning could not start (2). Check Nearby devices permission.", LunaFailures.scanFailed(2).message)

        val (port, luna) = setup()
        val events = collect(luna.connect(ConnectTarget.Nearby(sighting)))
        runCurrent()
        port.phase.value = ConnectionPhase.AWAITING_APPROVAL
        runCurrent()
        port.fail(LunaFailures.connect(ConnectionPhase.AWAITING_APPROVAL))
        runCurrent()
        val failure = assertIs<ConnectionEvent.Failed>(events.last()).failure
        assertTrue(failure.reason == ConnectionFailure.Reason.NotApproved && failure.phase == CorePhase.AWAITING_APPROVAL)
    }

    @Test
    fun aNewerAttemptEndsTheOlder() = runTest {
        val (port, luna) = setup()
        val a = collect(luna.connect(ConnectTarget.Nearby(sighting)))
        runCurrent()
        val b = collect(luna.connect(ConnectTarget.Nearby(sighting)))
        runCurrent()
        port.phase.value = ConnectionPhase.AWAITING_APPROVAL
        runCurrent()
        port.goLive()
        runCurrent()
        assertTrue(a.none { it is ConnectionEvent.Connected || it is ConnectionEvent.Failed }, "the older attempt ends without an outcome")
        assertTrue(a.none { (it as? ConnectionEvent.Progress)?.progress?.phase == CorePhase.AWAITING_APPROVAL })
        assertIs<ConnectionEvent.Connected>(b.last())
        assertEquals(2, port.connects.size)
    }

    /**
     * Multiview's add: a camera seen over Bluetooth (not yet saved) goes straight onto the shared
     * network. The setup's password is kept, the record is saved once the camera moves (so a later
     * connect can ask it back), and the connected record has the camera's own Wi-Fi and the setup,
     * the setup preferred.
     */
    @Test
    fun aNearbyCameraConnectsStraightOntoAWiFiSetup() = runTest {
        val (port, luna) = setup()
        val stamped = mutableListOf<SavedCamera>()
        luna.saveRecord = { stamped += it }
        val events = collect(luna.connect(sighting, onto = LunaStationNetwork("Studio", "synthetic1", hotspot = false)))
        runCurrent()
        assertTrue(port.connects == listOf(camera) && port.routes == listOf(station("Studio", "synthetic1")))
        assertEquals("synthetic1", port.stationPassword("Studio", hotspot = false))
        port.phase.value = ConnectionPhase.CONNECTING_GATT
        runCurrent()
        port.phase.value = ConnectionPhase.AWAITING_APPROVAL
        runCurrent()
        assertTrue(stamped.isEmpty(), "nothing is saved before the camera moves")
        port.phase.value = ConnectionPhase.JOINING_WIFI
        runCurrent()
        assertEquals(1, stamped.size)
        val remembered = stamped.last()
        val wifi = remembered.routes.first { it.kind == RouteKind.INFRASTRUCTURE_NETWORK }
        assertTrue(remembered.id == camera && remembered.preferredRoute == wifi.id, "remembered before the camera moves")
        port.joinedSSID.value = "LUNA-1A2B"
        port.connectedModel = LunaModel.ULTRA
        port.goLive()
        runCurrent()
        val live = assertIs<ConnectionEvent.Connected>(events.last()).camera.saved
        assertEquals(listOf(RouteKind.CAMERA_ACCESS_POINT, RouteKind.INFRASTRUCTURE_NETWORK), live.routes.map { it.kind })
        assertTrue(live.preferredRoute == live.routes[1].id && live.routes[1].network == "Studio")
        assertEquals("LUNA-1A2B", live.routes[0].network)
        assertTrue(live.advertisedName == "Luna 1A2B" && live.model == "Insta360 Luna Ultra")
    }

    /**
     * A sighting the operator cannot reach or does not approve never becomes a saved camera: the
     * attempt failed before the camera moved, so there is nothing to ask back later.
     */
    @Test
    fun aNearbyCameraThatFailsBeforeItMovesLeavesNoRecord() = runTest {
        val (port, luna) = setup()
        val stamped = mutableListOf<SavedCamera>()
        luna.saveRecord = { stamped += it }
        val events = collect(luna.connect(sighting, onto = LunaStationNetwork("Studio", "synthetic1", hotspot = false)))
        runCurrent()
        port.phase.value = ConnectionPhase.CONNECTING_GATT
        runCurrent()
        port.phase.value = ConnectionPhase.AWAITING_APPROVAL
        runCurrent()
        port.fail(LunaFailures.connect(ConnectionPhase.AWAITING_APPROVAL))
        runCurrent()
        assertEquals(ConnectionFailure.Reason.NotApproved, assertIs<ConnectionEvent.Failed>(events.last()).failure.reason)
        assertTrue(stamped.isEmpty(), "no record for a camera that never moved")

        // A network the camera cannot use fails on the network step, before Bluetooth starts.
        val unusable = LunaStationNetwork("Studio", "short", hotspot = false)
        val refused = assertFailsWith<LunaStationFailure> { LunaStationJoin.check(unusable) }.failure
        val again = collect(luna.connect(sighting, onto = unusable))
        runCurrent()
        port.fail(refused)
        runCurrent()
        assertEquals(refused.code, assertIs<ConnectionEvent.Failed>(again.last()).failure.code)
        assertTrue(stamped.isEmpty(), "no record for a camera the network step never moved")
    }

    /**
     * A sighting that is already a saved camera goes onto the network as an added setup on its own
     * record: its camera Wi-Fi, its other setups and its serial stay. Without that record the target
     * is refused, since a record made from the sighting would replace the saved one.
     */
    @Test
    fun aSavedNearbyCameraKeepsItsRecordOnANetwork() = runTest {
        val (port, luna) = setup()
        val stamped = mutableListOf<SavedCamera>()
        luna.saveRecord = { stamped += it }
        val saved = SavedCamera(
            id = camera, integration = luna.id, device = CameraDeviceID.durable("SN-LUNA", luna.id),
            advertisedName = "Luna 1A2B", model = "Insta360 Luna Ultra",
            routes = listOf(ap, SavedRoute(key = "hotspot", kind = RouteKind.PHONE_HOTSPOT, network = "Rig phone", bluetooth = true)),
        )
        val nearby = sighting.copy(savedID = saved.id)
        val studio = LunaStationNetwork("Studio", "synthetic1", hotspot = false)
        assertNull(LunaIntegration.target(nearby, studio))
        val refused = collect(luna.connect(nearby, onto = studio))
        runCurrent()
        assertIs<ConnectionEvent.Failed>(refused.single())
        assertTrue(port.connects.isEmpty() && stamped.isEmpty(), "the saved camera is never replaced")

        port.connectedSerial = "SN-LUNA"
        val events = collect(luna.connect(nearby, onto = studio, saved = saved))
        runCurrent()
        assertEquals(listOf(station("Studio", "synthetic1")), port.routes)
        val remembered = stamped.last()
        assertEquals(
            listOf(RouteKind.CAMERA_ACCESS_POINT, RouteKind.PHONE_HOTSPOT, RouteKind.INFRASTRUCTURE_NETWORK),
            remembered.routes.map { it.kind }, "a saved camera's record remembers the move at once, as Add setup does",
        )
        assertEquals(saved.device, remembered.device)
        port.goLive()
        runCurrent()
        val live = assertIs<ConnectionEvent.Connected>(events.last()).camera.saved
        assertEquals(listOf(RouteKind.CAMERA_ACCESS_POINT, RouteKind.PHONE_HOTSPOT, RouteKind.INFRASTRUCTURE_NETWORK), live.routes.map { it.kind })
        assertTrue(live.routes[0].network == "LUNA-1A2B" && live.device == saved.device)
        assertEquals(live.routes[2].id, live.preferredRoute)
    }

    @Test
    fun aNearbyCameraConnectsStraightOntoThisPhonesHotspot() = runTest {
        val (port, luna) = setup()
        val events = collect(luna.connect(sighting, onto = LunaStationNetwork("Rig iPhone", "synthetic2", hotspot = true)))
        runCurrent()
        assertEquals(listOf(station("Rig iPhone", "synthetic2", hotspot = true)), port.routes)
        port.goLive()
        runCurrent()
        val record = assertIs<ConnectionEvent.Connected>(events.last()).camera.saved
        val hotspot = record.routes.first { it.kind == RouteKind.PHONE_HOTSPOT }
        assertTrue(hotspot.network == "Rig iPhone" && record.preferredRoute == hotspot.id)
    }

    /** An attempt starts when collected: the consumer replaces one that has not started by cancelling it. */
    @Test
    fun replacingBeforeTheTaskStartsDoesNotConnectTheOldCamera() = runTest {
        val (port, luna) = setup()
        val previous = mutableListOf<ConnectionEvent>()
        backgroundScope.launch { luna.connect(ConnectTarget.Nearby(sighting)).collect { previous += it } }.cancel()
        val replacement = sighting.copy(id = "AA:BB:CC:DD:EE:02")
        val events = collect(luna.connect(ConnectTarget.Nearby(replacement)))
        runCurrent()
        assertEquals(listOf(replacement.id), port.connects)
        port.goLive()
        runCurrent()
        assertEquals(replacement.id, assertIs<ConnectionEvent.Connected>(events.last()).camera.saved.id)
        assertTrue(previous.isEmpty(), "the replaced attempt never ran")
    }

    @Test
    fun cancellingAnOldConsumerLeavesTheReplacementLive() = runTest {
        val (port, luna) = setup()
        val old = backgroundScope.launch { luna.connect(ConnectTarget.Nearby(sighting)).collect {} }
        runCurrent()
        // The recovery owner has already replaced the dial when the UI drops its stream.
        port.disconnect()
        port.connect(sighting.id)
        old.cancel()
        port.goLive()
        runCurrent()
        assertTrue(port.attempt?.isActive == true)
        assertEquals(ConnectionPhase.LIVE, port.phase.value)
    }

    @Test
    fun cancellingTheConsumerDisconnects() = runTest {
        val (port, luna) = setup()
        val job = backgroundScope.launch(start = CoroutineStart.UNDISPATCHED) { luna.connect(ConnectTarget.Nearby(sighting)).collect {} }
        runCurrent()
        val before = port.disconnects
        job.cancel()
        runCurrent()
        assertEquals(before + 1, port.disconnects)
    }

    /**
     * Multiview's close asks each camera back onto its own Wi-Fi. One backend, one link: an attempt
     * in flight ends first, and the backend's answer (here: still switching) is the caller's to retry.
     */
    @Test
    fun returningToTheAccessPointEndsAnAttemptAndAsksTheBackend() = runTest {
        val (port, luna) = setup()
        val events = collect(luna.connect(ConnectTarget.Nearby(sighting)))
        runCurrent()
        assertEquals(listOf(camera), port.connects)
        val busy = LunaAccessPointReturn.Deferred(LunaAccessPointReturn.cameraBusy)
        port.accessPointReturns += busy
        val saved = SavedCamera(id = camera, integration = luna.id, advertisedName = "Luna 1A2B", model = "Insta360 Luna Ultra")
        assertEquals(busy, luna.returnToAccessPoint(saved))
        runCurrent()
        assertTrue(port.returns == listOf(camera) && port.disconnects >= 1)
        assertTrue(events.none { it is ConnectionEvent.Connected }, "the ended attempt must not connect")
        val unknown = SavedCamera(id = "6F9619FF-8B86-D011-B42D-00C04FC964FF", integration = luna.id, advertisedName = "", model = "")
        assertTrue(!luna.returnToAccessPoint(unknown).isRetryable)
        // Android takes a Bluetooth address in uppercase only.
        val lowercase = unknown.copy(id = camera.lowercase())
        assertTrue(!luna.returnToAccessPoint(lowercase).isRetryable)
        assertEquals(listOf(camera), port.returns, "a record that is no Luna camera id never reaches the backend")
    }

    @Test
    fun forgetDropsTheSavedWiFiOnly() = runTest {
        val (port, luna) = setup()
        luna.forget(SavedCamera(id = camera, integration = luna.id, advertisedName = "", model = ""))
        assertEquals(listOf(camera), port.forgotten)
    }

    private fun describe(prompt: ConnectionPrompt): String = when (prompt) {
        is ConnectionPrompt.ApproveOnCamera -> "approve: ${prompt.text}"
        is ConnectionPrompt.AcceptNetworkJoin -> "join ${prompt.network}: ${prompt.text}"
        is ConnectionPrompt.Integration -> "integration: ${prompt.text}"
    }
}
