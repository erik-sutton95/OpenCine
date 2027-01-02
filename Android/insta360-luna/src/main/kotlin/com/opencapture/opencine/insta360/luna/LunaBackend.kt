package com.opencapture.opencine.insta360.luna

import android.annotation.SuppressLint
import android.bluetooth.BluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.net.Network
import android.os.ParcelUuid
import com.opencapture.opencine.core.ConnectionFailure
import com.opencapture.opencine.core.ConnectionPhase as CorePhase
import com.opencapture.opencine.core.RecoveryAction
import com.opencapture.opencine.core.CameraSessionID
import com.opencapture.opencine.core.ConnectionState
import com.opencapture.opencine.core.ControlAuthority
import com.opencapture.opencine.media.CameraMediaService
import com.opencapture.opencine.media.MediaBrowseBinding
import com.opencapture.opencine.media.MediaServiceException
import com.opencapture.opencine.media.MediaServiceFailure
import com.opencapture.opencine.platform.CameraApJoinPolicy
import com.opencapture.opencine.platform.CameraApJoiner
import com.opencapture.opencine.platform.SharedWiFiPath
import com.opencapture.opencine.platform.WifiLowLatencyLock
import com.opencapture.opencine.platform.withCredentialIO
import com.opencapture.opencine.insta360.shell.*
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.net.InetSocketAddress
import java.net.Socket
import java.util.UUID
import javax.net.SocketFactory

/**
 * Luna transport, status and controls. No Compose or packet logs. Camera Wi-Fi credentials are kept
 * only through the host's [savedWifi] / [saveWifi] (Keystore-sealed on the app side), called off Main
 * through the shared credential IO helper, one transaction at a time.
 * [clientIdentityPreferences] names the SharedPreferences file holding the camera authorization
 * identity; the default keeps OpenInstaCine's saved approvals, another app passes its own.
 * Wi-Fi and hotspot setups ([LunaRoute.Station]) keep their passwords through the host's
 * [savedStations] / [keepStation], called the same way. Several backends on one setup's network
 * (multicam) share one [stationPath], so one camera's cleanup never unbinds another's network.
 */
@SuppressLint("MissingPermission")
class LunaBackend(
    context: Context,
    private val savedWifi: (cameraId: String) -> Pair<String, String>? = { null },
    private val saveWifi: (cameraId: String, ssid: String, password: String) -> Unit = { _, _, _ -> },
    clientIdentityPreferences: String = DEFAULT_CLIENT_IDENTITY_PREFERENCES,
    /** Drops the camera's saved Wi-Fi from the host's store (forget); the approval identity stays. */
    private val forgetWifi: (cameraId: String) -> Unit = {},
    private val mediaTransfer: LunaMediaTransferPort? = null,
    /** Wi-Fi and hotspot setups this phone keeps, oldest first (the setup wizard's saved networks). */
    private val savedStations: () -> List<LunaStationNetwork> = { emptyList() },
    private val keepStation: (LunaStationNetwork) -> Unit = {},
    /**
     * This phone's path to a Wi-Fi or hotspot setup's network. Null gives this backend its own;
     * backends connected at once pass the same one: its join and process binding are held per
     * backend and let go when the last one releases.
     */
    stationPath: SharedWiFiPath? = null,
    /** The app's name in operator-facing messages ("<name> currently supports ..."). */
    private val appName: String = "This app",
) : CameraBackend, CameraControls, CameraMediaStore, CoreSessionSource, LunaConnectPort, LunaMediaCatalogRecordSource,
    LunaStationPort {
    companion object {
        /** OpenInstaCine's persisted name. Changing it orphans every saved camera approval. */
        const val DEFAULT_CLIENT_IDENTITY_PREFERENCES = "openinstacine.client-identity"
        /** The camera's address on its own access point. */
        const val CAMERA_HOST = "192.168.42.1"
        private const val CONTROL_PORT = 6666
    }
    private val context = context.applicationContext
    private val bluetooth = context.getSystemService(BluetoothManager::class.java)
    /** The shared camera-AP join: the Luna AP hands out 192.168.42.x; a lost AP ends the session at once. */
    private val joiner = CameraApJoiner(
        context,
        CameraApJoinPolicy(
            isCameraClientAddress = { it.startsWith("192.168.42.") },
            reassociationGraceMillis = 0,
            log = { _, _, message -> android.util.Log.i("LunaBackend", message) },
        ),
    ).also { it.onPathLost = { tcp?.fail(IllegalStateException("Camera Wi-Fi disconnected")) } }
    /** This phone on a Wi-Fi or hotspot setup's network (iOS `LunaStationPath`). */
    private val station = stationPath ?: SharedWiFiPath(context, log = { _, _, message -> android.util.Log.i("LunaBackend", "luna: $message") })
    /** True while a connect over a setup's network runs: it never used the camera access point. */
    private var stationConnect = false
    private val wifiLock = WifiLowLatencyLock(context)
    /** Serializes the host's blocking credential reads and writes (Keystore). */
    private val credentialTransaction = Mutex()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    /** The host's Wi-Fi store is Keystore-sealed and blocks in Keystore2 backoff (the Pocket ANR,
     * OPENPOCKETCINE-ANDROID-13): never on Main, one transaction at a time. */
    private val preferences = context.getSharedPreferences(clientIdentityPreferences, Context.MODE_PRIVATE)
    private val clientIdentity: String = preferences.getString("authorization-id", null) ?: UUID.randomUUID().toString().uppercase().also { preferences.edit().putString("authorization-id", it).apply() }
    override val capabilities = setOf(
        CameraCapability.LIVE_VIDEO, CameraCapability.GIMBAL, CameraCapability.ZOOM,
        CameraCapability.FOCUS, CameraCapability.TRACKING, CameraCapability.CAMERA_SETTINGS,
        CameraCapability.RECORD, CameraCapability.CAMERA_MEDIA,
    )
    private val _phase = MutableStateFlow(ConnectionPhase.IDLE)
    override val phase = _phase.asStateFlow()
    private val _found = MutableStateFlow<List<CameraIdentity>>(emptyList())
    override val found = _found.asStateFlow()
    private val _connected = MutableStateFlow<CameraIdentity?>(null)
    override val connected = _connected.asStateFlow()
    /** The body this connection identified (Bluetooth or the control link); null before. */
    @Volatile override var connectedModel: LunaModel? = null
        private set
    @Volatile override var connectedSerial: String? = null
        private set
    private val _snapshot = MutableStateFlow(CameraSnapshot())
    override val snapshot = _snapshot.asStateFlow()
    private val _failure = MutableStateFlow<String?>(null)
    override val failure = _failure.asStateFlow()
    /** [failure] typed: reason, phase, the same copy and the recovery actions. */
    private val _failureDetail = MutableStateFlow<ConnectionFailure?>(null)
    override val failureDetail = _failureDetail.asStateFlow()
    override val attempt: Job? get() = connectJob
    private val _radioOn = MutableStateFlow(bluetooth?.adapter?.isEnabled == true)
    override val radioOn = _radioOn.asStateFlow()
    private val _scanBlocked = MutableStateFlow(false)
    override val scanBlocked = _scanBlocked.asStateFlow()
    private val _joinedSSID = MutableStateFlow<String?>(null)
    override val joinedSSID = _joinedSSID.asStateFlow()
    private val _stationNote = MutableStateFlow<String?>(null)
    override val stationNote = _stationNote.asStateFlow()
    /**
     * Where this connection reaches the camera: its own access point, or the address a Wi-Fi or
     * hotspot setup found it at. Control and files use it.
     */
    @Volatile var cameraHost = CAMERA_HOST
        private set
    /**
     * Hosts other connections of this app hold on a Wi-Fi or hotspot setup's network (their
     * [cameraHost]s); this backend's search never probes them. Null searches every host. Read on
     * the main thread.
     */
    override var stationHostsInUse: (() -> Set<String>)? = null
    /**
     * Where each camera was last reached on a Wi-Fi or hotspot setup's network, so its next connect
     * over that setup opens it there first, without Bluetooth (LAN first). Main thread only.
     */
    private val stationHosts = HashMap<String, LunaStationHost>()

    /** Where the camera was last reached on a Wi-Fi or hotspot setup's network; null when it was not, or has since gone back to its own Wi-Fi. */
    fun stationHost(id: String): LunaStationHost? = stationHosts[id]

    /**
     * Hands back an address kept elsewhere (a Multiview journal), or drops it with null. The next
     * connect over that setup opens the camera there first and still checks its serial.
     */
    fun rememberStationHost(host: LunaStationHost?, id: String) {
        if (host == null) stationHosts.remove(id) else stationHosts[id] = host
    }
    private val video = MutableSharedFlow<EncodedVideoFrame>(extraBufferCapacity = 8, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    override val frames: Flow<EncodedVideoFrame> = video.asSharedFlow()
    private val trackFlow = MutableSharedFlow<CameraTrackFrame>(extraBufferCapacity = 8, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    override val trackFrames: Flow<CameraTrackFrame> = trackFlow.asSharedFlow()
    private val noticeFlow = MutableSharedFlow<CameraNotice>(extraBufferCapacity = 8, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    override val notices: Flow<CameraNotice> = noticeFlow.asSharedFlow()
    /** Receive thread only. The camera repeats the frame with every video frame; only changes go out. */
    private var lastTrack: LunaTrackFrame? = null
    private var connectJob: Job? = null
    private var keyframeJob: Job? = null

    /** Thread-safe. One outstanding request per connection, including a short cooldown. */
    fun requestKeyframe(generation: Long) {
        scope.launch {
            val channel = tcp ?: return@launch
            if (generation != mediaConnectionGeneration || _phase.value != ConnectionPhase.LIVE ||
                livePaused || connectJob?.isActive != true || keyframeJob?.isActive == true) return@launch
            keyframeJob = launch {
                runCatching { channel.request(LunaControl.keyframe.code, LunaControl.keyframe.body) }
                delay(1_000)
            }
        }
    }
    private var scanActive = false
    @Volatile private var socket: Socket? = null
    @Volatile private var tcp: LunaChannel? = null
    private var gatt: LunaGatt? = null
    // Status, merged across partial reads like the iOS session. Main thread only.
    private var settings: LunaPhotographySettings? = null
    private var device: LunaDeviceStatus? = null
    private var capture: LunaCaptureStatus? = null
    /** Active shooting mode (video until the camera says otherwise); its settings bank is [functionMode]. */
    private var mode = LunaShootingMode.VIDEO
    private val functionMode get() = mode.functionMode
    private var settingsRefresh: Job? = null
    private val _readout = MutableStateFlow(CameraReadout())
    override val readout = _readout.asStateFlow()
    /** OpenCineCore session for the current camera: recording, ISO, shutter and WB go through it. */
    private var session: LunaCameraSession? = null
    @Volatile private var mediaConnectionGeneration = 0L
    override val frameConnectionGeneration: Long get() = mediaConnectionGeneration
    private var connectedMedia: LunaMediaService? = null
    /** Native host preparation must validate this captured session/epoch before acting. */
    var prepareMediaLiveReturn: (suspend (MediaBrowseBinding) -> Unit)? = null
    private val mediaSourceState: LunaMediaSourceState?
        get() {
            val currentSession = session ?: return null
            val snapshot = currentSession.snapshots.value
            if (tcp == null || _phase.value != ConnectionPhase.LIVE ||
                snapshot.connection != ConnectionState.Ready || snapshot.authority != ControlAuthority.Owner) return null
            return LunaMediaSourceState(currentSession.id, snapshot.epoch, mediaConnectionGeneration, cameraHost)
        }
    private val mediaPort = object : LunaMediaSourcePort {
        override val mediaSourceState: LunaMediaSourceState? get() = this@LunaBackend.mediaSourceState
        override val mediaTransfer: LunaMediaTransferPort? get() = this@LunaBackend.mediaTransfer
        override val mediaThumbnailsAvailable: Boolean get() = true
        override suspend fun mediaRequest(request: LunaControl.Request, source: LunaMediaSourceState): ByteArray =
            requestMedia(request, source)
        override suspend fun encodeMediaThumbnail(response: ByteArray): ByteArray =
            this@LunaBackend.encodeMediaThumbnail(response)
        override suspend fun prepareMediaReturn(binding: MediaBrowseBinding) {
            prepareMediaLiveReturn?.invoke(binding)
        }
        override fun mediaBrowseChanged(active: Boolean, binding: MediaBrowseBinding, source: LunaMediaSourceState) {
            if (mediaSourceState != source) return
            if (active) { mediaPausedBinding = binding; livePaused = true }
            else if (mediaPausedBinding == binding) {
                mediaPausedBinding = null
                // Preserve the donor's restart grace; this timer is not a new source frame report.
                lastVideoAt.set(android.os.SystemClock.elapsedRealtime()); livePaused = false
            }
        }
    }
    private val lastVideoAt = java.util.concurrent.atomic.AtomicLong()
    /** Live video is stopped on purpose while the album is open; the watchdog must not fire. */
    @Volatile private var livePaused = false
    private var mediaPausedBinding: MediaBrowseBinding? = null
    private val scanner = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val record = result.scanRecord ?: return
            if (record.serviceUuids?.contains(ParcelUuid(LunaGatt.SERVICE)) != true) return
            // A Luna advertises no model; the body is known once Bluetooth reads its identity.
            val name = record.deviceName ?: result.device.name ?: LunaModel.FAMILY_NAME
            val identity = CameraIdentity(result.device.address, name, LunaModel.FAMILY_REPORTED_NAME)
            _found.update { cameras -> (cameras.filterNot { it.id == identity.id } + identity).sortedBy { it.advertisedName } }
        }
        override fun onScanFailed(code: Int) { scanActive = false; _scanBlocked.value = true; fail(LunaFailures.scanFailed(code)); setPhase(ConnectionPhase.FAILED) }
    }
    override fun startScan() {
        if (connectJob?.isActive == true) return
        _radioOn.value = bluetooth?.adapter?.isEnabled == true
        if (!_radioOn.value) { _scanBlocked.value = true; setPhase(ConnectionPhase.IDLE); return }
        _failure.value = null; _failureDetail.value = null
        stopScan()
        // Null while the radio is turning off (SDK 37 annotates it; 36 left it a platform type).
        val leScanner = bluetooth.adapter.bluetoothLeScanner
        if (leScanner == null) { _radioOn.value = false; _scanBlocked.value = true; setPhase(ConnectionPhase.IDLE); return }
        try {
            leScanner.startScan(listOf(ScanFilter.Builder().setServiceUuid(ParcelUuid(LunaGatt.SERVICE)).build()), ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), scanner)
            scanActive = true; _scanBlocked.value = false; setPhase(ConnectionPhase.SCANNING)
        } catch (_: SecurityException) { _scanBlocked.value = true; fail(LunaFailures.discoveryDenied); setPhase(ConnectionPhase.FAILED) }
    }
    private fun fail(failure: ConnectionFailure) { _failure.value = failure.message; _failureDetail.value = failure }
    override fun stopScan() { if (scanActive) { val _ = runCatching { bluetooth?.adapter?.bluetoothLeScanner?.stopScan(scanner) } }; scanActive = false }
    override fun hasSeen(id: String): Boolean = _found.value.any { it.id == id }
    override suspend fun hasSavedWiFi(id: String): Boolean =
        withCredentialIO({ true }, transaction = credentialTransaction) { savedSerial(id) != null && savedWifi(id) != null }
    override fun connect(id: String) = connect(id, LunaRoute.CameraWiFi())

    /**
     * Camera Wi-Fi (Bluetooth first, saved Wi-Fi as the fallback), or a Wi-Fi or hotspot setup: the
     * camera joins that network over Bluetooth and this phone finds it there. A camera last reached
     * on that network is opened at its address there first, without Bluetooth (LAN first).
     */
    override fun connect(id: String, route: LunaRoute) = connect(id, route, expectedSerial = null)
    override fun connect(id: String, route: LunaRoute, expectedSerial: String?) =
        start(id, route, lanOnly = null, expectedSerial = expectedSerial)

    /**
     * Opens the camera at [at] on [on], LAN only (Swift `connect(to:at:on:)`): this phone joins the
     * network, the address is probed, the control link opens there with [LunaStationHost.serial] as
     * the expected serial, and live view starts, as this backend's connection ([attempt], [phase],
     * [failureDetail]). No Bluetooth and no fallback: an address from another network, without a
     * serial or held by another connection of this app ([stationHostsInUse]) is refused at once and
     * returned, before this backend's connection or network changes; one that is silent or answers
     * as another camera fails the connect, so the caller (a Multiview member link) decides when to
     * move the camera again. Null once the connect started. Main thread. Hardware-untested.
     */
    override fun connect(id: String, at: LunaStationHost, on: LunaStationNetwork): ConnectionFailure? {
        LunaStationOpen.refusal(at, on, stationHostsHeld)?.let { return it }
        start(id, LunaRoute.Station(on), lanOnly = at, expectedSerial = at.serial)
        return null
    }

    /** Hosts other connections of this app hold on a setup's network ([stationHostsInUse]). */
    private val stationHostsHeld: Set<String> get() = stationHostsInUse?.invoke().orEmpty()

    /** The connect over [route]; [lanOnly] opens a Wi-Fi or hotspot setup's camera at that address only. */
    private fun start(id: String, route: LunaRoute, lanOnly: LunaStationHost?, expectedSerial: String?) {
        connectedMedia?.retire()
        mediaConnectionGeneration += 1
        val frameGeneration = mediaConnectionGeneration
        val previous = connectJob
        previous?.cancel()
        socket?.close()
        stopScan()
        connectJob = scope.launch {
            previous?.join()
            _failure.value = null; _failureDetail.value = null; _stationNote.value = null
            cameraHost = CAMERA_HOST
            connectedModel = null
            connectedSerial = null
            _connected.value = _found.value.firstOrNull { it.id == id } ?: CameraIdentity(id, LunaModel.FAMILY_NAME, LunaModel.FAMILY_REPORTED_NAME)
            try { runCamera(id, frameGeneration, route, lanOnly, expectedSerial) }
            catch (error: Exception) {
                // A withTimeout inside (GATT, greeting) is a CancellationException too; only a real cancel propagates.
                currentCoroutineContext().ensureActive()
                if (frameGeneration != mediaConnectionGeneration) return@launch
                fail((error as? LunaStationFailure)?.failure ?: (error as? LunaUnsupportedCamera)?.failure
                    ?: LunaFailures.connect(_phase.value, advertising = _found.value.any { it.id == id }))
                setPhase(ConnectionPhase.FAILED)
            } finally { cleanup() }
        }
    }
    private suspend fun runCamera(
        id: String, frameGeneration: Long, route: LunaRoute, lanOnly: LunaStationHost?, expectedSerial: String?,
    ): Unit = coroutineScope {
        val identity = clientIdentity.toByteArray()
        // Initiator 1 follows the hardware-verified bootstrap; IDs are this installation's own.
        val authBody = LunaWire.blob(1, identity) + LunaWire.integer(2, 1) + LunaWire.blob(3, identity)
        // iOS `connect`: Bluetooth first whenever the camera advertises (it wakes the camera AP, which the
        // Luna turns off when idle); saved Wi-Fi is the fallback for a camera this run has not seen.
        val current = { frameGeneration == mediaConnectionGeneration }
        val cached = withCredentialIO(current, transaction = credentialTransaction) { savedSerial(id) }
        if (expectedSerial != null && cached != null && expectedSerial != cached) {
            throw LunaStationFailure(LunaDeviceIdentity.wrongCamera)
        }
        val requiredSerial = expectedSerial ?: cached
        if (route is LunaRoute.Station) {
            stationConnect = true
            val network = route.network
            var live = false
            val remember = { host: String, serial: String ->
                live = true
                stationHosts[id] = LunaStationHost(network.ssid, network.hotspot, host, serial)
            }
            if (lanOnly != null) {
                openAtKnownHost(authBody, frameGeneration, network, lanOnly) { remember(lanOnly.host, lanOnly.serial) }
                return@coroutineScope
            }
            // LAN first: a camera last reached on this network is opened at its address there,
            // without Bluetooth; only when it does not answer as this camera is it moved again.
            val known = stationHosts[id]?.takeIf { requiredSerial == null || it.serial == requiredSerial }
            LunaStationReconnect.run(
                known, network, stationHostsHeld, reached = { live },
                log = { android.util.Log.i("LunaBackend", it) },
                direct = { host -> openAtKnownHost(authBody, frameGeneration, network, host) { remember(host.host, host.serial) } },
                move = {
                    moveAndFind(id, authBody, frameGeneration, network, current, requiredSerial, known?.takeIf { it.isOn(network) }?.host, remember)
                },
            )
            return@coroutineScope
        }
        // A setup may have left the camera on another network: it is asked back over Bluetooth.
        val restoreAccessPoint = (route as LunaRoute.CameraWiFi).restoreAccessPoint
        // A subnet is not a camera identity. Legacy entries need one BLE handoff before reuse.
        val saved = if (cached == null) null else withCredentialIO(current, transaction = credentialTransaction) {
            savedWifi(id)?.let { cached to it }
        }
        val shortcut = saved?.takeIf { !restoreAccessPoint && !hasSeen(id) }?.let { (serial, wifi) ->
            val (ssid, password) = wifi
            setPhase(ConnectionPhase.JOINING_WIFI)
            try { serial to joinRetrying(ssid, password, budgetMs = 20_000).also { _joinedSSID.value = ssid } }
            catch (error: Exception) {
                currentCoroutineContext().ensureActive()
                android.util.Log.i("LunaBackend", "luna: saved Wi-Fi join failed, falling back to Bluetooth")
                null
            }
        }
        val (verifiedSerial, network) = shortcut
            ?: bootstrapOverBluetooth(id, authBody, current, restoreAccessPoint, requiredSerial)
        // The join bound the process: media HTTP (192.168.42.1:80) goes through the shared OkHttp
        // client, as for DJI. Live view pulls frame by frame, so the radio must not doze.
        wifiLock.acquire()
        setPhase(ConnectionPhase.OPENING_DATALINK)
        val cameraSocket = withContext(Dispatchers.IO) {
            network.socketFactory.createSocket().also { socket = it; it.tcpNoDelay = true; it.soTimeout = 10_000; it.connect(InetSocketAddress(CAMERA_HOST, CONTROL_PORT), 8_000) }
        }
        // On its own access point, the camera's address on a setup's network is gone.
        runLive(cameraSocket, authBody, frameGeneration, verifiedSerial) { stationHosts.remove(id) }
    }

    /**
     * BLE approval and the encrypted Wi-Fi credential read, then the camera AP join (credentials saved):
     * the serial Bluetooth read and the joined network.
     * [restoreAccessPoint] first asks a camera a setup may have moved back onto its own access point.
     */
    private suspend fun bootstrapOverBluetooth(
        id: String, authBody: ByteArray, current: () -> Boolean, restoreAccessPoint: Boolean, expectedSerial: String?,
    ): Pair<String, Network> {
        val (link, serial, reply) = authorizeOverBluetooth(id, authBody)
        val (ssid, password) = saveCameraWiFi(id, serial, reply, expectedSerial, current)
        if (restoreAccessPoint) {
            android.util.Log.i("LunaBackend", "luna: asking the camera back onto its own Wi-Fi")
            link.request(LunaStationWire.SET_WIFI_MODE, LunaStationWire.wifiMode(LunaStationWire.Mode.ACCESS_POINT, LunaStationWire.countryCode(reply)), encrypted = true)
        }
        gatt?.close(); gatt = null
        setPhase(ConnectionPhase.JOINING_WIFI)
        // iOS joins for up to 120 s after the BLE handoff: the AP can take most of a minute to come up.
        return serial to joinRetrying(ssid, password, budgetMs = 120_000).also { _joinedSSID.value = ssid }
    }

    private fun savedSerial(id: String): String? =
        preferences.getString("wifi.serial.$id", null)?.takeIf { it.isNotBlank() }

    /** The host keeps the password sealed. Only the BLE identity goes beside the approval ID. */
    private suspend fun saveCameraWiFi(
        id: String, serial: String, reply: ByteArray, expectedSerial: String? = null, current: () -> Boolean,
    ): Pair<String, String> {
        val wifi = LunaWire.bytes(LunaWire.bytes(reply, 2), 36)
        val ssid = LunaWire.text(wifi, 1); val password = LunaWire.text(wifi, 2)
        check(ssid.isNotBlank() && password.length in 8..63)
        withCredentialIO(current, transaction = credentialTransaction) {
            val expected = expectedSerial ?: savedSerial(id)
            if (serial.isBlank() || (expected != null && serial != expected)) {
                throw LunaStationFailure(LunaDeviceIdentity.wrongCamera)
            }
            saveWifi(id, ssid, password)
            preferences.edit().putString("wifi.serial.$id", serial).apply()
        }
        return ssid to password
    }

    /** A setup's network once the phone is on it: the hosts to search (nearest first) and how to open sockets there. */
    private class StationSetup(val hosts: List<String>, val open: () -> Socket)

    /**
     * The camera at [known] on the setup's network, LAN only ([LunaStationOpen]): this phone on the
     * network (no Bluetooth), the address probed, and the control link opened there with the serial
     * its last connect proved ([runLive] refuses another camera before anything else is sent to it).
     * [onLive] runs once the camera is live.
     */
    private suspend fun openAtKnownHost(authBody: ByteArray, frameGeneration: Long, network: LunaStationNetwork, known: LunaStationHost, onLive: () -> Unit) {
        var setup: StationSetup? = null
        LunaStationOpen.run(
            known, network, stationHostsHeld,
            join = {
                setPhase(ConnectionPhase.JOINING_WIFI)
                _stationNote.value = "Reconnecting to the camera on “${network.ssid}”…"
                setup = joinStationNetwork(network, listOf(known.host))
                wifiLock.acquire()
            },
            probe = { host -> withContext(Dispatchers.IO) { LunaStationSearch.probe(host, CONTROL_PORT, LunaWire.prefix, checkNotNull(setup).open) } },
            open = { host, serial ->
                cameraHost = host
                setPhase(ConnectionPhase.OPENING_DATALINK)
                var live = false
                try {
                    val cameraSocket = withContext(Dispatchers.IO) {
                        checkNotNull(setup).open().also { socket = it; it.tcpNoDelay = true; it.soTimeout = 10_000; it.connect(InetSocketAddress(host, CONTROL_PORT), 8_000) }
                    }
                    runLive(cameraSocket, authBody, frameGeneration, serial, station = network) { live = true; onLive() }
                } catch (error: Exception) {
                    if (!live) {
                        if ((error as? LunaStationFailure)?.failure?.reason == ConnectionFailure.Reason.WrongCamera) {
                            android.util.Log.i("LunaBackend", "luna: another camera answered at the known address")
                        }
                        cameraHost = CAMERA_HOST
                    }
                    throw error
                }
            },
        )
    }

    /**
     * The Bluetooth step: the camera moved onto the setup's network, this phone joined, and the
     * camera searched for there ([preferred] after any address the camera reported). [onLive] gets
     * the camera's address and serial once it is live.
     */
    private suspend fun moveAndFind(
        id: String, authBody: ByteArray, frameGeneration: Long, network: LunaStationNetwork, current: () -> Boolean,
        expectedSerial: String?, preferred: String?, onLive: (host: String, serial: String) -> Unit,
    ) {
        var joinedAtMs: Long? = null
        val (serial, reported) = moveToStation(id, authBody, network, current, expectedSerial) {
            joinedAtMs = android.os.SystemClock.elapsedRealtime()
        }
        val ssid = network.ssid
        val setup = joinStationNetwork(network, listOfNotNull(reported, preferred))
        _stationNote.value = "Finding the camera on “$ssid”…"
        wifiLock.acquire()
        // Several cameras may share the network: a host whose serial is not this camera's is
        // closed and skipped, and the search goes on (Swift `findRequestedCamera`).
        val budget = joinedAtMs?.takeIf {
            network.password.isEmpty() && LunaStationKeepAlive.needsRenewal(_snapshot.value.firmware)
        }?.let {
            val remaining = it + LunaStationKeepAlive.LIFETIME_MS - android.os.SystemClock.elapsedRealtime()
            (remaining - LunaStationKeepAlive.RESPONSE_MS).coerceAtLeast(0)
        } ?: 60_000L
        LunaStationSearch.findRequested(
            setup.hosts, CONTROL_PORT, LunaWire.prefix, budgetMs = budget,
            excluding = stationHostsHeld, open = setup.open, isCurrent = current,
        ) { host ->
            cameraHost = host
            android.util.Log.i("LunaBackend", "luna: camera found on the setup's network")
            setPhase(ConnectionPhase.OPENING_DATALINK)
            val cameraSocket = withContext(Dispatchers.IO) {
                setup.open().also { socket = it; it.tcpNoDelay = true; it.soTimeout = 10_000; it.connect(InetSocketAddress(host, CONTROL_PORT), 8_000) }
            }
            try {
                runLive(cameraSocket, authBody, frameGeneration, serial, station = network, joinedAtMs = joinedAtMs) { onLive(host, serial) }
            } catch (failure: LunaStationFailure) {
                if (failure.failure.reason == ConnectionFailure.Reason.WrongCamera) {
                    android.util.Log.i("LunaBackend", "luna: another camera answered on the setup's network; searching on")
                    cameraHost = CAMERA_HOST
                    setPhase(ConnectionPhase.JOINING_WIFI)
                }
                throw failure
            }
        } ?: throw LunaStationFailure(stationFailure(
            ConnectionFailure.Reason.NotFound, "station.camera-not-found",
            "The camera joined “$ssid”, but this phone could not find it there. Check that the network lets its devices reach each other, then connect again.",
        ))
    }

    /**
     * Station mode over the encrypted Bluetooth session ([LunaStationWire]): the camera leaves its
     * access point, joins [network] and reports the result; the network then goes into its list.
     * The camera AP is never joined. Returns the serial Bluetooth read and any address the camera
     * reported.
     */
    private suspend fun moveToStation(
        id: String, authBody: ByteArray, network: LunaStationNetwork, current: () -> Boolean,
        expectedSerial: String?, joined: () -> Unit,
    ): Pair<String, String?> {
        LunaStationJoin.check(network)
        val authorized = authorizeOverBluetooth(id, authBody)
        saveCameraWiFi(id, authorized.serial, authorized.credentials, expectedSerial, current)
        return authorized.serial to moveAuthorized(authorized, network, joined)
    }

    /**
     * The move itself, on the authorized Bluetooth link: SET_WIFI_MODE station, the phone's details,
     * the join ([LunaStationJoin]) and the camera's remembered network; Bluetooth then closes.
     * Returns any address the camera reported.
     */
    private suspend fun moveAuthorized(authorized: Authorized, network: LunaStationNetwork, joined: () -> Unit = {}): String? {
        val link = authorized.link
        val reply = authorized.credentials
        setPhase(ConnectionPhase.JOINING_WIFI)
        _stationNote.value = "Moving the camera to “${network.ssid}”…"
        val ssid = network.ssid
        link.request(LunaStationWire.SET_WIFI_MODE, LunaStationWire.wifiMode(LunaStationWire.Mode.STATION, LunaStationWire.countryCode(reply)), encrypted = true)
        runCatching {
            link.request(
                LunaStationWire.PHONE_INFO,
                LunaStationWire.phoneInfo(LunaStationWire.Platform.ANDROID, android.os.Build.MANUFACTURER.orEmpty(), android.os.Build.MODEL.orEmpty(), android.os.Build.VERSION.RELEASE.orEmpty()),
                encrypted = true,
            )
        }.onFailure { if (it is CancellationException && !currentCoroutineContext().isActive) throw it }
        val result = LunaStationJoin(
            send = { ssid, password ->
                link.request(LunaStationWire.SET_WIFI_CONNECTION_INFO, LunaStationWire.join(ssid, password), encrypted = true)
            },
            events = link.stationEvents,
        ).run(network)
        joined()
        android.util.Log.i("LunaBackend", "luna: station join $result")
        runCatching { link.request(LunaStationWire.SET_AVAILABLE_WIFI, LunaStationWire.remember(ssid, network.password), encrypted = true) }
            .onFailure { if (it is CancellationException && !currentCoroutineContext().isActive) throw it }
        gatt?.close(); gatt = null
        return result.address
    }

    /** The Bluetooth authorization [authorizeForStation] left open for [moveOntoStation]. */
    private var stationAuthorization: Authorized? = null

    /**
     * A Multiview add's first step ([LunaStationCommissioner], Swift `authorizeForStation(_:)`): this
     * backend's connection ends, then Bluetooth reaches the camera [id], the camera approves this
     * phone (the operator may have to tap Allow) and the encrypted credential read runs. Returns the
     * serial Bluetooth read; the authorized link stays open for [moveOntoStation] until
     * [disconnect]. Fails with [LunaStationStepFailure] (Bluetooth closed); a cancelled caller ends
     * it. Main thread. Hardware-untested.
     */
    override suspend fun authorizeForStation(id: String): String {
        val identity = clientIdentity.toByteArray()
        val authBody = LunaWire.blob(1, identity) + LunaWire.integer(2, 1) + LunaWire.blob(3, identity)
        val previous = connectJob
        disconnect()
        val job = scope.async {
            previous?.join()
            try {
                val authorized = authorizeOverBluetooth(id, authBody)
                saveCameraWiFi(id, authorized.serial, authorized.credentials) { true }
                authorized
            } catch (error: Exception) {
                gatt?.close(); gatt = null
                if (error is CancellationException && !isActive) throw error
                throw LunaStationStepFailure(stationStepFailure(error, advertising = _found.value.any { it.id == id }))
            }
        }
        connectJob = job
        val authorized = try { job.await() } catch (cancelled: CancellationException) {
            job.cancel()
            // The authorization finished as the caller was cancelled: its Bluetooth link was never
            // handed over, so it closes here.
            if (job.isCompleted && !job.isCancelled) { gatt?.close(); gatt = null }
            throw cancelled
        }
        stationAuthorization = authorized
        return authorized.serial
    }

    /**
     * A Multiview add's second step (Swift `moveOntoStation(_:)`): the camera [authorizeForStation]
     * authorized leaves its access point and joins [network] (the same requests, in the same order,
     * as a setup's connect sends), then Bluetooth closes. This phone joins nothing and opens no
     * control link. Returns any address the camera reported. Main thread. Hardware-untested.
     */
    override suspend fun moveOntoStation(network: LunaStationNetwork): String? {
        val authorized = stationAuthorization ?: throw LunaStationStepFailure(stationFailure(
            ConnectionFailure.Reason.Other, "station.not-authorized", "The camera is not connected over Bluetooth. Add it again.",
        ))
        stationAuthorization = null
        val job = scope.async {
            try {
                LunaStationJoin.check(network)
                moveAuthorized(authorized, network)
            } catch (error: Exception) {
                gatt?.close(); gatt = null
                if (error is CancellationException && !isActive) throw error
                throw LunaStationStepFailure((error as? LunaStationFailure)?.failure ?: stationStepFailure(error, advertising = true))
            } finally { _stationNote.value = null }
        }
        connectJob = job
        return try { job.await() } catch (cancelled: CancellationException) { job.cancel(); throw cancelled }
    }

    /** A station step's failure with the copy the backend shows for its phase. */
    private fun stationStepFailure(error: Exception, advertising: Boolean): ConnectionFailure =
        (error as? LunaStationFailure)?.failure ?: (error as? LunaUnsupportedCamera)?.failure ?: LunaFailures.connect(_phase.value, advertising)

    /**
     * Whether a Luna answers its control port at [host] on [network] (the greeting probe the station
     * search sends): no session, no request. False when this phone is not on [network].
     */
    override suspend fun probeStation(host: String, network: LunaStationNetwork): Boolean {
        val local = station.addressWithPrefix(network.hotspot)?.first ?: return false
        val factory = if (network.hotspot) null else station.network()?.socketFactory
        val open: () -> Socket = {
            (factory ?: SocketFactory.getDefault()).createSocket().also { if (factory == null) it.bind(InetSocketAddress(local, 0)) }
        }
        return withContext(Dispatchers.IO) { LunaStationSearch.probe(host, CONTROL_PORT, LunaWire.prefix, open) }
    }

    /** Seconds since the last video unit while the camera is live; null otherwise. */
    override val secondsSinceVideo: Double?
        get() = if (_phase.value != ConnectionPhase.LIVE) null
        else (android.os.SystemClock.elapsedRealtime() - lastVideoAt.get()) / 1_000.0

    /**
     * This phone on [network] (or its own hotspot), the process bound to it for media, and the hosts
     * to search there: [preferred] first, then the subnet nearest first. Never the camera's own network.
     */
    private suspend fun joinStationNetwork(network: LunaStationNetwork, preferred: List<String>): StationSetup {
        val (local, prefix) = joinPhone(network)
        _joinedSSID.value = network.ssid
        val factory = if (network.hotspot) null else station.network()?.socketFactory
        // Media HTTP goes through the shared client, which follows the process's network.
        if (!network.hotspot && !station.bindProcess(owner = this)) android.util.Log.i("LunaBackend", "luna: setup network not bound for media")
        val open: () -> Socket = {
            (factory ?: SocketFactory.getDefault()).createSocket().also { socket ->
                // The hotspot's tethering interface: never the default (cellular) route.
                if (factory == null) socket.bind(InetSocketAddress(local, 0))
            }
        }
        val first = preferred.distinct()
        return StationSetup(first + LunaStationWire.candidates(local, prefix).filter { it !in first }, open)
    }

    /**
     * This phone on [network] (a router's Wi-Fi; a hotspot is this phone's own) and its address and
     * prefix there. Never the camera's own network.
     */
    private suspend fun joinPhone(network: LunaStationNetwork): Pair<String, Int> {
        fun usable(address: Pair<String, Int>?) = address?.takeIf { !it.first.startsWith("169.254.") && !it.first.startsWith("192.168.42.") }
        station.hotspot = network.hotspot
        if (network.hotspot) {
            // Held like a join, so another member's cleanup never resets the shared hotspot flag.
            station.hold(owner = this)
            val deadline = android.os.SystemClock.elapsedRealtime() + 5_000
            while (true) {
                usable(station.addressWithPrefix(true))?.let { return it }
                if (android.os.SystemClock.elapsedRealtime() >= deadline) throw LunaStationFailure(stationFailure(
                    ConnectionFailure.Reason.JoinFailed, "station.hotspot-off",
                    "Turn on this phone's hotspot in Settings, then connect again.",
                    listOf(RecoveryAction.OpenSettings, RecoveryAction.Retry),
                ))
                delay(200)
            }
        }
        if (station.currentSsid() != network.ssid && !station.join(network.ssid, network.password, owner = this)) {
            throw LunaStationFailure(stationFailure(
                ConnectionFailure.Reason.JoinFailed, "station.phone-join",
                "This phone could not join “${network.ssid}”. Join it in Settings › Wi-Fi, then connect again.",
                listOf(RecoveryAction.OpenSettings, RecoveryAction.Retry),
            ))
        }
        val deadline = android.os.SystemClock.elapsedRealtime() + 15_000
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            val name = station.currentSsid()
            usable(station.addressWithPrefix(false))?.let { if (name == null || name == network.ssid) return it }
            delay(250)
        }
        throw LunaStationFailure(stationFailure(
            ConnectionFailure.Reason.JoinFailed, "station.phone-not-joined",
            "This phone is not on “${network.ssid}”. Join it in Settings › Wi-Fi, then connect again.",
            listOf(RecoveryAction.OpenSettings, RecoveryAction.Retry),
        ))
    }

    private fun stationFailure(reason: ConnectionFailure.Reason, code: String, message: String, actions: List<RecoveryAction> = listOf(RecoveryAction.Retry)) =
        LunaFailures.failure(reason, code, message, CorePhase.JOINING_NETWORK, actions)

    /** What Bluetooth bootstrapping yields: the link, the camera's serial and the credential read's reply. */
    private data class Authorized(val link: LunaChannel, val serial: String, val credentials: ByteArray)

    /**
     * Bluetooth through the camera's approval and the encrypted credential read. The serial read
     * here is checked on the Wi-Fi link (Swift `authorizeOverBluetooth`).
     */
    private suspend fun authorizeOverBluetooth(id: String, authBody: ByteArray): Authorized =
        authorizeLink(reachOverBluetooth(id), authBody)

    /**
     * The camera's Bluetooth link (GATT). [reports] false keeps the connect phases out of it (a
     * return to the access point is no connection).
     */
    private suspend fun reachOverBluetooth(id: String, reports: Boolean = true): LunaChannel {
        if (reports) setPhase(ConnectionPhase.CONNECTING_GATT)
        val ble = LunaGatt(context); gatt = ble
        ble.connect(checkNotNull(bluetooth?.adapter).getRemoteDevice(id))
        return ble.channel
    }

    /**
     * On the Bluetooth link: the camera's identity, the encrypted session, this phone's approval and
     * the encrypted credential read. [reports] false keeps the connect phases and the snapshot out
     * of it. A camera that does not approve this phone throws [LunaNotApproved].
     */
    private suspend fun authorizeLink(link: LunaChannel, authBody: ByteArray, reports: Boolean = true): Authorized {
        val (serial, credentials) = bluetoothAuthorization(link, reports).run(authBody)
        return Authorized(link, serial, credentials)
    }

    /** The authorization on [link] ([authorizeLink], a return to the access point). */
    private fun bluetoothAuthorization(link: LunaChannel, reports: Boolean) = LunaBluetoothAuthorization(
        request = { code, body, encrypted -> link.request(code, body, encrypted) },
        agreed = { link.key = it },
        approvals = { link.approvals.receive() },
        phase = { if (reports) setPhase(it) },
        identified = { model, firmware -> if (reports) { identified(model); _snapshot.value = CameraSnapshot(firmware = firmware) } },
        appName = appName,
    )

    /** The connection reached [model]: the connected camera carries its name and lens range from now on. */
    private fun identified(model: LunaModel) {
        connectedModel = model
        _connected.update { camera -> camera?.copy(modelName = model.reportedName) }
    }

    /**
     * The control link and live session on [cameraSocket]. A camera whose serial is not
     * [expectedSerial] is refused before anything else is sent to it (`wifi.serial-mismatch`). On a
     * Wi-Fi or hotspot setup ([station]) the camera is asked to stay on that network
     * ([LunaStationKeepAlive]).
     */
    private suspend fun runLive(
        cameraSocket: Socket, authBody: ByteArray, frameGeneration: Long, expectedSerial: String,
        station: LunaStationNetwork? = null, joinedAtMs: Long? = null, onLive: () -> Unit = {},
    ): Unit = coroutineScope {
        lastVideoAt.set(android.os.SystemClock.elapsedRealtime())
        // A camera on a shared network can send unsolicited packets before it is identified.
        val authorized = java.util.concurrent.atomic.AtomicBoolean(false)
        fun acceptsMedia() = authorized.get() && isActive && frameGeneration == mediaConnectionGeneration
        var sequence = 0L // Only the TCP receive loop calls video.
        val channel = LunaChannel(
            send = { bytes -> withContext(Dispatchers.IO) { cameraSocket.getOutputStream().write(bytes); cameraSocket.getOutputStream().flush() } },
            video = { bytes, tick ->
                if (acceptsMedia()) {
                    lastVideoAt.set(android.os.SystemClock.elapsedRealtime())
                    video.tryEmit(EncodedVideoFrame(bytes, tick, frameGeneration, sequence++))
                }
            },
            notify = { message ->
                if (acceptsMedia()) {
                    val note = LunaNotification.parse(message.code, message.body)
                    launch { if (acceptsMedia()) handle(note) }
                }
            },
            track = { frame ->
                if (acceptsMedia() && frame != lastTrack) {
                    lastTrack = frame
                    frame.shared?.let(trackFlow::tryEmit)
                }
            },
            imu = imu@{ samples ->
                if (!acceptsMedia()) return@imu
                val now = android.os.SystemClock.elapsedRealtime()
                synchronized(headPitch) { headPitch.ingest(samples, commanding = now - gimbalCommandAt < 500) }
                imuAt = now
            },
        )
        lastTrack = null
        tcp = channel
        val receiver = launch(Dispatchers.IO) {
            try {
                val buffer = ByteArray(65536)
                while (isActive) {
                    val count = cameraSocket.getInputStream().read(buffer)
                    check(count >= 0) { "Camera closed TCP" }
                    if (count > 0) channel.receive(buffer.copyOf(count))
                }
            } catch (error: Exception) { channel.fail(error) }
        }
        var heartbeat: Job? = null
        var keepAlive: Job? = null
        var watchdog: Job? = null
        var poll: Job? = null
        try {
            channel.raw(LunaWire.prefix)
            withTimeout(8_000) { channel.greeting.await() }
            heartbeat = launch { try { while (isActive) { channel.heartbeat(); delay(2_000) } } catch (error: Exception) { channel.fail(error) } }
            val tcpInfo = LunaWire.bytes(channel.request(8, LunaDeviceIdentity.request), 2)
            val tcpModel = checkNotNull(LunaModel.identify(LunaWire.text(tcpInfo, 48))) { "The Wi-Fi device is not a supported Luna camera" }
            LunaDeviceIdentity.mismatch(tcpInfo, expectedSerial)?.let { throw LunaStationFailure(it) }
            check(LunaWire.number(channel.request(39, authBody), 1) == 0L) { "TCP identity was not authorized" }
            currentCoroutineContext().ensureActive()
            check(frameGeneration == mediaConnectionGeneration)
            authorized.set(true)
            identified(tcpModel)
            if (station != null && LunaStationKeepAlive.needsRenewal(LunaWire.text(tcpInfo, 30))) {
                if (station.password.isNotEmpty()) {
                    _stationNote.value = "This camera may leave Wi-Fi after a minute. Use Camera Wi-Fi for a longer session."
                } else keepAlive = launch(start = CoroutineStart.UNDISPATCHED) {
                    LunaStationKeepAlive.run(
                        station, send = { code, body -> channel.request(code, body) },
                        log = { android.util.Log.i("LunaBackend", it) },
                        nowMs = android.os.SystemClock::elapsedRealtime,
                        events = channel.stationEvents, joinedAtMs = joinedAtMs,
                        recover = { channel.fail(IllegalStateException("Station renewal was not confirmed")) },
                    )
                }
            }
            channel.request(15)
            // Shooting view first: without it the gimbal stays asleep pointing down.
            val wake = LunaControl.accessCameraFileState(LunaControl.SHOOTING_VIEW_ACCESS_STATE)
            val _ = runCatching { channel.request(wake.code, wake.body) }
            channel.request(1, LunaWire.liveBody)
            currentCoroutineContext().ensureActive()
            check(frameGeneration == mediaConnectionGeneration)
            // Connected admits the monitor surface. A decoded presentation establishes video.
            connectedSerial = expectedSerial
            setPhase(ConnectionPhase.LIVE)
            onLive()
            launch {
                delay(350)
                requestKeyframe(frameGeneration)
            }
            lastVideoAt.set(android.os.SystemClock.elapsedRealtime())
            launch { syncClock() }
            // Keyframes, bounded single-flight live restarts, then session recovery (`LunaFeedStall`).
            // While the camera records, only keyframes until the long recording bound: a restart
            // or session recovery mid-take can end it (OPENINSTACINE-IOS-S).
            watchdog = launch {
                val stall = LunaFeedStall()
                while (isActive) {
                    delay(1_000)
                    val now = android.os.SystemClock.elapsedRealtime()
                    val silence = if (livePaused) 0.0 else (now - lastVideoAt.get()) / 1_000.0
                    when (stall.tick(silence, now / 1_000.0, recording = capture?.isRecording == true)) {
                        LunaFeedStall.Action.NONE -> {}
                        LunaFeedStall.Action.REQUEST_KEYFRAME -> requestKeyframe(frameGeneration)
                        LunaFeedStall.Action.RESTART_LIVE -> launch {
                            val _ = runCatching { channel.request(LunaControl.stopLive.code, LunaControl.stopLive.body) }
                            val _ = runCatching { channel.request(wake.code, wake.body) }
                            val _ = runCatching { channel.request(LunaControl.startLive.code, LunaControl.startLive.body) }
                            stall.restartFinished()
                        }
                        LunaFeedStall.Action.ESCALATE -> {
                            channel.fail(IllegalStateException("No live video received"))
                            break
                        }
                    }
                }
            }
            // Same cadence as iOS: capture state every second (REC timer), battery and storage every 5 s.
            poll = launch {
                refreshStatus()
                var tick = 0
                while (isActive) {
                    delay(1_000)
                    tick += 1
                    refreshCapture()
                    if (tick % 5 == 0) {
                        refreshDevice(LunaControl.statusRequest)
                        refreshRemainingTime()
                    }
                }
            }
            throw channel.failure.await()
        } finally {
            keyframeJob?.cancel()
            keyframeJob = null
            // Another camera gets nothing beyond the identity read.
            if (authorized.getAndSet(false)) withContext(NonCancellable) { withTimeoutOrNull(1_500) { runCatching { channel.request(2) } } }
            poll?.cancel(); watchdog?.cancel(); heartbeat?.cancel(); keepAlive?.cancel(); cameraSocket.close(); receiver.cancel(); channel.close(); tcp = null
            settingsRefresh?.cancel(); livePaused = false; mediaPausedBinding = null
            settings = null; device = null; capture = null; mode = LunaShootingMode.VIDEO; publish()
        }
    }
    /**
     * iOS `joinRetrying`: 35 s attempts until [budgetMs] runs out, 3 s apart, alternating two join
     * configurations (plain, then a directed hidden-SSID probe for an AP that is not beaconing yet), and
     * done as soon as the phone is on 192.168.42.x (auto-join, or the operator joined in Settings).
     */
    private suspend fun joinRetrying(ssid: String, password: String, budgetMs: Long): Network {
        val deadline = android.os.SystemClock.elapsedRealtime() + budgetMs
        var attempt = 0
        while (true) {
            attempt += 1
            if (joiner.adoptJoinedNetwork() || joinNetwork(ssid, password, hidden = attempt % 2 == 0) || joiner.adoptJoinedNetwork()) {
                joiner.network()?.let { return it }
            }
            android.util.Log.i("LunaBackend", "luna: Wi-Fi join attempt $attempt failed")
            check(android.os.SystemClock.elapsedRealtime() < deadline) { "Camera Wi-Fi did not come up" }
            delay(3_000)
        }
    }
    /** One specifier request, released when it does not connect within 35 s (no scan wait: iOS asks at once). */
    private suspend fun joinNetwork(ssid: String, password: String, hidden: Boolean): Boolean =
        withTimeoutOrNull(36_000) {
            joiner.join(ssid, password, timeoutMillis = 35_000, hidden = hidden, preScanMillis = 0)
        } == true
    private fun cleanup() {
        gatt?.close(); gatt = null
        val _ = runCatching { socket?.close() }; socket = null
        // A setup's connect never joined the camera access point; releasing the joiner would
        // unbind the process from the network other cameras still use.
        if (!stationConnect) joiner.release()
        stationConnect = false
        if (station.release(owner = this)) station.hotspot = false
        wifiLock.release()
        _joinedSSID.value = null
        connectedSerial = null
        _stationNote.value = null
    }
    override fun disconnect() {
        // A station step's Bluetooth link is no connection job's: it closes here.
        if (stationAuthorization != null) { stationAuthorization = null; gatt?.close(); gatt = null }
        connectedMedia?.retire(); mediaConnectionGeneration += 1
        stopScan(); connectJob?.cancel(); val _ = runCatching { socket?.close() }
        setPhase(ConnectionPhase.IDLE); _failure.value = null; _failureDetail.value = null
    }
    /** Wi-Fi and hotspot setups this phone keeps (the setup wizard's saved networks), oldest first. */
    suspend fun stations(): List<LunaStationNetwork> =
        withCredentialIO({ true }, transaction = credentialTransaction) { savedStations() }

    override suspend fun stationPassword(network: String, hotspot: Boolean): String? =
        withCredentialIO({ true }, transaction = credentialTransaction) {
            savedStations().firstOrNull { it.ssid == network && it.hotspot == hotspot }?.password
        }

    override suspend fun saveStation(network: LunaStationNetwork) {
        withCredentialIO({ true }, transaction = credentialTransaction) { keepStation(network) }
    }

    override suspend fun forget(id: String) {
        stationHosts.remove(id)
        withCredentialIO({ true }, transaction = credentialTransaction) {
            forgetWifi(id)
            preferences.edit().remove("wifi.serial.$id").apply()
        }
    }

    /**
     * Asks the camera back onto its own Wi-Fi over Bluetooth, as Multiview's close does for a camera
     * it moved onto a shared network (Swift `returnToAccessPoint(cameraID:)`): authorize,
     * SET_WIFI_MODE 147 for access point mode, disconnect. This backend's own connection ends first
     * and the return runs as its job, so a newer connect (or a caller that stops waiting) cancels
     * it; nothing else is sent, so no recording is stopped, and this phone joins no network. One try: a deferred result may be tried
     * again ([LunaAccessPointReturn.retrying]). Throws only [CancellationException].
     * Hardware-untested.
     */
    override suspend fun returnToAccessPoint(id: String): LunaAccessPointReturn {
        val identity = clientIdentity.toByteArray()
        val authBody = LunaWire.blob(1, identity) + LunaWire.integer(2, 1) + LunaWire.blob(3, identity)
        // One job owns the Bluetooth link: the return takes the connection's place synchronously, as
        // [connect] does, so a connect started meanwhile cancels it instead of sharing the link.
        val previous = connectJob
        disconnect()
        val job = scope.async {
            previous?.join()
            val result = LunaAccessPointRestore(
                link = { bluetoothAuthorization(reachOverBluetooth(id, reports = false), reports = false) },
                authBody = authBody,
                close = { gatt?.close(); gatt = null },
            ).run()
            android.util.Log.i("LunaBackend", "luna: return to access point ${result.failure?.code ?: "done"}")
            if (result == LunaAccessPointReturn.Returned) stationHosts.remove(id)
            result
        }
        connectJob = job
        // A caller that stops waiting (Multiview's close aborted) ends the return: no late 147.
        return try { job.await() } catch (cancelled: CancellationException) { job.cancel(); throw cancelled }
    }
    override fun close() { disconnect(); cleanup(); scope.cancel() }
    override fun sceneActive(active: Boolean) {
        // A foreground reconnect belongs to CamerasModel: the app asks it on resume so the card
        // and wizard show the attempt. A backend dial here connected outside every attempt, with
        // no progress and no monitor opened (IA-320).
    }

    // Status. Same reads as iOS `LunaCameraBackend.refreshStatus` and its notification handling.
    private suspend fun call(request: LunaControl.Request): ByteArray? {
        val channel = tcp ?: return null
        return runCatching { channel.request(request.code, request.body) }.getOrNull()
    }
    /**
     * iOS `syncCameraClock`: the Luna's timecode is time of day from its own clock. Set it like the
     * official app on connect (options 12/13/175), then to the millisecond with cmd 214, twice,
     * each stamped at send (a GET round trip on the camera AP is about 4 ms).
     */
    private suspend fun syncClock() {
        val zone = java.util.TimeZone.getDefault()
        val now = System.currentTimeMillis()
        call(LunaControl.setClock(now / 1000, zone.getOffset(now) / 1000, zone.id)) ?: return
        for (count in 0..1) call(LunaControl.syncTimeAccurate(System.currentTimeMillis(), count))
        android.util.Log.i("LunaBackend", "luna: camera clock synced")
    }
    private fun publish() { _readout.value = LunaReadout.readout(settings, device, capture) }
    private fun applyDevice(status: LunaDeviceStatus) {
        device = device?.merge(status) ?: status
        status.shootingMode?.let { mode = it }
        session?.ingest(status)
        publish()
    }
    private fun applySettings(update: LunaPhotographySettings) {
        // A reply for another bank (a mode change in flight) is not this mode's settings.
        if (update.functionMode != null && update.functionMode != functionMode) return
        settings = settings?.merge(update) ?: update
        session?.ingest(update)
        publish()
    }
    private fun applyCapture(status: LunaCaptureStatus) { capture = status; session?.ingest(status); publish() }
    private suspend fun refreshCapture() {
        call(LunaControl.captureStatus)?.let { runCatching { LunaCaptureStatus.fromResponse(it) }.getOrNull() }?.let(::applyCapture)
    }
    /** Every phase change also tells the session; LIVE is a new control epoch. */
    private fun setPhase(phase: ConnectionPhase) {
        _phase.value = phase
        session?.linkChanged(phase, connectedSerial)
    }

    override fun openSession(): LunaCameraSession {
        connectedMedia?.retire(); connectedMedia = null
        val previous = session
        val next = LunaCameraSession(
            send = { request -> (tcp ?: throw IllegalStateException("The camera connection is not open.")).request(request.code, request.body) },
            functionMode = { functionMode },
            readSettings = ::refreshSettings,
            readCapture = ::refreshCapture,
            scope = scope,
            backendCapabilities = { capabilities },
            noteGimbalCommand = { gimbalCommandAt = android.os.SystemClock.elapsedRealtime() },
        )
        next.configureLens(zoomRange)
        session = next
        previous?.closeNow(com.opencapture.opencine.core.SessionCloseReason.REPLACED)
        if (_phase.value == ConnectionPhase.LIVE) next.linkChanged(ConnectionPhase.LIVE, connectedSerial)
        return next
    }

    override fun mediaService(session: CameraSessionID): CameraMediaService? {
        if (this.session?.id != session) return null
        connectedMedia?.takeIf { it.sessionID == session }?.let { return it }
        return LunaMediaService(session, mediaPort, scope).also { connectedMedia = it }
    }

    public override fun mediaCatalogRecord(asset: com.opencapture.opencine.media.MediaAssetID,
        binding: MediaBrowseBinding): LunaMediaCatalogRecord? = connectedMedia?.catalogRecord(asset, binding)

    private suspend fun requestMedia(request: LunaControl.Request, source: LunaMediaSourceState): ByteArray {
        if (mediaSourceState != source) throw MediaServiceException(MediaServiceFailure.RETIRED)
        val currentSession = session ?: throw MediaServiceException(MediaServiceFailure.RETIRED)
        val reply = currentSession.mediaRequest(request, source.epoch)
        if (mediaSourceState != source) throw MediaServiceException(MediaServiceFailure.RETIRED)
        return reply
    }

    private suspend fun refreshDevice(request: LunaControl.Request) {
        call(request)?.let { runCatching { LunaDeviceStatus.parse(it) }.getOrNull() }?.let(::applyDevice)
    }
    private suspend fun refreshSettings() {
        call(LunaControl.getPhotographyOptions(LunaControl.settingTypes, functionMode))
            ?.let { runCatching { LunaPhotographySettings.parse(it) }.getOrNull() }?.let(::applySettings)
    }
    /** Option 99 for the active mode: remaining record time per card, as the official app polls it. */
    private suspend fun refreshRemainingTime() {
        call(LunaControl.remainingTimeRequest(functionMode))
            ?.let { runCatching { LunaPhotographySettings.parse(it) }.getOrNull() }?.let(::applySettings)
    }
    /** One full read: device status, the active mode (so the right settings bank), settings, capture state. */
    private suspend fun refreshStatus() {
        refreshDevice(LunaControl.statusRequest)
        refreshDevice(LunaControl.shootingModeRequest)
        refreshSettings()
        refreshRemainingTime()
        refreshCapture()
    }
    private suspend fun handle(note: LunaNotification) {
        when (note) {
            is LunaNotification.Capture -> applyCapture(note.status)
            // iOS `applyTrackingState`: 1 / 2 locked, anything else ended (the camera cancelled it).
            is LunaNotification.Tracking -> noticeFlow.tryEmit(CameraNotice.Tracking(note.state == 1L || note.state == 2L))
            // Capture ended on the camera: re-read the capture state now so REC clears without waiting for the poll.
            is LunaNotification.CaptureStopped -> {
                noticeFlow.tryEmit(CameraNotice.CaptureStopped(note.errorCode))
                refreshCapture()
            }
            is LunaNotification.PhotographyChanged -> applySettings(note.settings)
            // The notice carries a partial view; re-read the whole status.
            is LunaNotification.SubMode, is LunaNotification.Storage, is LunaNotification.Battery -> {
                refreshDevice(LunaControl.statusRequest)
                refreshDevice(LunaControl.shootingModeRequest)
                refreshSettings()
            }
            else -> Unit
        }
    }
    override fun requestSettingsRefresh() {
        settingsRefresh?.cancel()
        settingsRefresh = scope.launch { delay(400); refreshSettings() }
    }

    // Controls. Same requests as the iOS session; each needs the live TCP control channel.
    /** 1x to the identified body's maximum; the protocol's 1...15 before a body is known. */
    override val zoomRange: ClosedFloatingPointRange<Double>
        get() = 1.0..(connectedModel?.maximumZoom ?: LunaControl.MAXIMUM_ZOOM)
    private suspend fun send(build: () -> LunaControl.Request): Boolean {
        val channel = tcp ?: return false
        if (_phase.value != ConnectionPhase.LIVE) return false
        val request = runCatching(build).getOrElse { return false }
        return runCatching { channel.request(request.code, request.body) }.isSuccess
    }
    private suspend fun commonSetting(value: com.opencapture.opencine.core.SettingValue): Boolean {
        val common = session ?: return false
        val receipt = common.submit(
            com.opencapture.opencine.core.CameraCommand(
                com.opencapture.opencine.core.CameraCommandIntent.Set(value),
                com.opencapture.opencine.core.CommandPreconditions(common.snapshots.value),
            ),
        )
        return when (receipt.stage) {
            com.opencapture.opencine.core.CommandStage.Accepted,
            com.opencapture.opencine.core.CommandStage.AwaitingObservation,
            com.opencapture.opencine.core.CommandStage.Confirmed -> true
            else -> false
        }
    }
    override suspend fun setZoom(factor: Double) =
        commonSetting(com.opencapture.opencine.core.SettingValue.Zoom(factor.coerceIn(zoomRange)))
    override suspend fun gimbalStick(pan: Double, tilt: Double): Boolean {
        if (pan != 0.0 || tilt != 0.0) gimbalCommandAt = android.os.SystemClock.elapsedRealtime()
        return send { LunaControl.gimbalStick(pan, tilt) }
    }
    // iOS: GET_ANGLE with a 1 s timeout, SET_ANGLE fire and forget within 2 s.
    override suspend fun gimbalAngle(): CameraGimbalAngle? {
        val channel = tcp?.takeIf { _phase.value == ConnectionPhase.LIVE } ?: return null
        val request = LunaControl.gimbalGetAngle
        val reply = withTimeoutOrNull(1_000) { runCatching { channel.request(request.code, request.body) }.getOrNull() } ?: return null
        return runCatching { LunaControl.gimbalAngle(reply) }.getOrNull()?.let { CameraGimbalAngle(it.pitch.toDouble(), it.yaw.toDouble()) }
    }
    override suspend fun gimbalSetAngle(pitch: Double, yaw: Double): Boolean {
        gimbalCommandAt = android.os.SystemClock.elapsedRealtime()
        return withTimeoutOrNull(2_000) { send { LunaControl.gimbalSetAngle(pitch.toFloat(), yaw.toFloat()) } } ?: false
    }
    private val headPitch = LunaHeadPitch()
    @Volatile private var imuAt = 0L
    @Volatile private var gimbalCommandAt = 0L
    override val gimbalHeadPitch: Double?
        get() = synchronized(headPitch) {
            headPitch.pitchDeg.takeIf { headPitch.sampleCount > 0 && android.os.SystemClock.elapsedRealtime() - imuAt <= 300 }
        }
    override suspend fun gimbalRecenter() = send { LunaControl.gimbal(2) }
    override suspend fun gimbalFlip() = send { LunaControl.gimbal(3) }
    /** Official ROI centred on the tap, kept inside the frame. */
    override suspend fun tapFocus(x: Double, y: Double) = send {
        val w = LunaControl.FOCUS_WIDTH
        val h = LunaControl.FOCUS_HEIGHT
        LunaControl.tapFocus((x - w / 2).coerceIn(0.0, 1 - w), (y - h / 2).coerceIn(0.0, 1 - h), w, h, functionMode)
    }
    override suspend fun startTracking(x: Double, y: Double, width: Double, height: Double) =
        send { LunaControl.openTracking(x.coerceIn(0.0, 1.0), y.coerceIn(0.0, 1.0), width.coerceIn(0.0, 1.0), height.coerceIn(0.0, 1.0)) }
    override suspend fun stopTracking() = send { LunaControl.cancelTracking }
    override suspend fun takePhoto() = send { LunaControl.takePicture() }
    override suspend fun setExposureBias(thirds: Int) = send { LunaControl.exposureBias(thirds / 3.0, functionMode) }
    override suspend fun setColorProfile(profile: CameraColorProfile) = with(LunaReadout) { send { LunaControl.colorMode(colors.key(profile), functionMode) } }
    override suspend fun setRecordFormat(id: Long) = send { LunaControl.recordResolution(id, functionMode) }
    override suspend fun setShootingMode(mode: CameraShootingMode): Boolean {
        val luna = with(LunaReadout) { shootingModes.key(mode) }
        this.mode = luna
        val ok = send { luna.request() }
        if (ok) scope.launch { refreshStatus() }
        return ok
    }
    override suspend fun setGimbalMode(mode: CameraGimbalMode) = with(LunaReadout) { send { LunaControl.gimbalMode(gimbalModes.key(mode), functionMode) } }
    override suspend fun setGimbalSpeed(speed: CameraGimbalSpeed) = with(LunaReadout) { send { LunaControl.gimbalFollowSpeed(gimbalSpeeds.key(speed), functionMode) } }
    override suspend fun setFocusMode(mode: CameraFocusMode): Boolean = when (mode) {
        CameraFocusMode.SINGLE -> commonSetting(com.opencapture.opencine.core.SettingValue.FocusMode(com.opencapture.opencine.core.FocusMode.SINGLE))
        CameraFocusMode.CONTINUOUS -> commonSetting(com.opencapture.opencine.core.SettingValue.FocusMode(com.opencapture.opencine.core.FocusMode.CONTINUOUS))
        CameraFocusMode.PRODUCT_SHOWCASE -> send { LunaControl.afMode(6, functionMode) }
    }
    override suspend fun setFaceMetering(on: Boolean) = send { LunaControl.faceMetering(on, functionMode) }

    // Media: cmd 13/38 list, cmd 11 thumbnail, cmd 12 delete; files over HTTP on 192.168.42.1.
    private suspend fun media(request: LunaControl.Request): ByteArray {
        val channel = checkNotNull(tcp) { "Connect the camera to browse clips." }
        check(_phase.value == ConnectionPhase.LIVE) { "Connect the camera to browse clips." }
        return channel.request(request.code, request.body)
    }
    override suspend fun listMedia(): List<CameraMediaItem> {
        val _ = runCatching { media(LunaControl.accessCameraFileState(LunaControl.ALBUM_ACCESS_STATE)) }
        val uris = LunaMediaFile.list(media(LunaControl.fileList())).first
        val infos = runCatching { LunaMediaFile.infoList(media(LunaControl.fileInfoList())) }.getOrDefault(emptyList()).associateBy { it.uri }
        return uris.map { infos[it] ?: LunaMediaFile(it) }.filterNot { it.isProxy }.map(LunaReadout::mediaItem)
    }
    override suspend fun thumbnailJpeg(path: String): ByteArray {
        return encodeMediaThumbnail(media(LunaControl.fileExtra(path, extraType = 2)))
    }
    private suspend fun encodeMediaThumbnail(response: ByteArray): ByteArray {
        val thumbnail = LunaThumbnail.parse(response)
        return withContext(Dispatchers.Default) {
            val bitmap = android.graphics.Bitmap.createBitmap(thumbnail.argb(), thumbnail.width, thumbnail.height, android.graphics.Bitmap.Config.ARGB_8888)
            java.io.ByteArrayOutputStream().also { bitmap.compress(android.graphics.Bitmap.CompressFormat.JPEG, 80, it); bitmap.recycle() }.toByteArray()
        }
    }
    override suspend fun deleteMedia(path: String) { media(LunaControl.deleteFiles(path)) }
    override suspend fun pauseLive() { livePaused = true; val _ = runCatching { media(LunaControl.stopLive) } }
    override suspend fun resumeLive() {
        val _ = runCatching { media(LunaControl.stopLive) }
        lastVideoAt.set(android.os.SystemClock.elapsedRealtime())
        livePaused = false
        val _ = runCatching { media(LunaControl.accessCameraFileState(LunaControl.SHOOTING_VIEW_ACCESS_STATE)) }
        val _ = runCatching { media(LunaControl.startLive) }
    }
}

/** A Wi-Fi or hotspot setup failure with its own copy (Swift `ConnectionFailure.luna` `station.*`). */
internal class LunaStationFailure(val failure: ConnectionFailure) : Exception(failure.message)
