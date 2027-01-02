import CryptoKit
import Foundation
import Insta360Protocol
import OpenCineCore
import OpenCineMedia

/// Insta360 Luna adapter: BLE consent + encrypted Wi-Fi credential bootstrap, then
/// plaintext UCD2 on TCP 6666 for control, status and HEVC preview.
///
/// ISO, shutter, white balance and record go through `session` (OpenCineCore), which owns
/// their requests and reported state. Other controls still use `send(_:)` with `LunaProtocol`
/// encoders and the typed `on…` callbacks. Wire bytes live in `Insta360Protocol`.
@MainActor
public final class LunaCameraBackend: CameraBackend {
    public let capabilities: CameraCapabilities = [
        .liveVideo, .recording, .exposure, .captureFormat, .whiteBalance, .focus, .zoom, .gimbal,
        .cameraMedia,
    ]
    public var eventHandler: ((CameraBackendEvent) -> Void)?
    /// Typed Luna status. Fired on the main actor.
    public var onDeviceStatus: ((LunaDeviceStatus) -> Void)?
    public var onSettings: ((LunaPhotographySettings) -> Void)?
    public var onCapture: ((LunaCaptureStatus) -> Void)?
    public var onNotification: ((LunaNotification) -> Void)?
    /// Deep Track box and state from the stream; only changes are delivered.
    public var onTrackFrame: ((LunaTrackFrame) -> Void)?
    /// Camera-head IMU (media 0x30), ~100 samples every 100 ms.
    public var onIMU: (([LunaIMUSample]) -> Void)?
    private var lastTrackFrame: LunaTrackFrame?
    public var onDeviceInformation: ((LunaDeviceInformation) -> Void)?
    /// Every request/notification summary, for the shell's diagnostics journal.
    public var onLog: ((String) -> Void)?
    /// Local Network evidence from the current connect only: a completed control handshake, or
    /// the camera link's explicit policy denial. Ordinary waiting is never reported.
    public var onLocalNetworkEvidence: ((CameraNetworkPermissionEvidence) -> Void)?
    /// Media packets seen per UCD2 subtype, with the first bytes of the latest (lab).
    public var mediaSubtypeStats: [UInt8: (count: Int, last: Data)] = [:]

    public var isOnCameraNetwork: Bool { LunaWiFi.localAddress != nil }
    public var isControlReady: Bool { handshakeComplete && isTCP }
    /// Settings bank of the camera's reported shooting mode (video 7 until one is reported).
    public private(set) var functionMode: UInt32 = LunaFunctionMode.normalVideo.rawValue
    /// The OpenCineCore session for the camera being connected; `openSession()` replaces it.
    public private(set) var session: LunaCameraSession?
    public private(set) var credentials: LunaStoredWiFi?
    /// The route of the latest connect, so the app's own reconnects (recovery, rejoin) keep a
    /// camera a setup moved on that setup.
    private var lastRoute: (camera: UUID, route: LunaRoute)?
    /// Where each camera was last reached on a Wi-Fi or hotspot setup's network, so its next
    /// connect over that setup opens it there first, without Bluetooth (LAN first).
    private var stationHosts: [UUID: LunaStationHost] = [:]
    /// The Bluetooth authorization `authorizeForStation` left open for `moveOntoStation`: its
    /// connect generation and the credential read's reply.
    private var stationAuthorization: (token: Int, credentials: Data)?
    /// Where this connection reaches the camera: its own access point, or the address a Wi-Fi or
    /// hotspot setup found it at. Control and files use it.
    public private(set) var cameraHost = LunaProtocol.defaultHost
    /// Hosts other connections of this app hold on a Wi-Fi or hotspot setup's network (their
    /// `cameraHost`s); this backend's search never probes them. Nil searches every host.
    public var stationHostsInUse: (@MainActor () -> Set<String>)?
    public private(set) var deviceInformation: LunaDeviceInformation?
    /// The body the last connection identified (Bluetooth or the control link); `nil` before.
    public var connectedModel: LunaModel? { deviceInformation?.lunaModel }

    /// App-supplied names (keychain service, operator-facing app name, log prefix).
    public let configuration: LunaIntegrationConfiguration
    private let store: LunaSecureStore
    private let bluetooth: LunaBluetooth
    private let tcp = LunaTCPTransport()
    private let existingNetwork: Bool
    private var identity: UUID?
    private var selected: MonitorCamera?
    private var sessionKey: SymmetricKey?
    private var bleParser = try! UCD2Reassembler(maximumFrameSize: 1024 * 1024)
    private var tcpParser = try! UCD2Reassembler()
    private var counter = LunaRequestCounter()
    private var heartbeat: Task<Void, Never>?
    private var statusPoll: Task<Void, Never>?
    /// Asks a camera on a Wi-Fi or hotspot setup to stay there (`LunaStationKeepAlive`).
    private var stationKeepAlive: Task<Void, Never>?
    private var generation = 0
    /// When the current connect first held its camera network address.
    private var reachableAt: ContinuousClock.Instant?
    /// The app's one retained hotspot owner for this backend; nil keeps the direct native calls.
    private let hotspot: CameraHotspotHost?
    private var connectedMedia: LunaMediaService?
    let mediaIO: (any LunaMediaIO)?
    /// App-owned native preparation, fenced by the captured session/epoch at composition.
    public var prepareMediaLiveReturn: (@MainActor (MediaBrowseBinding) async -> Void)?
    private var isTCP = false
    private var liveStartAttempted = false
    private var handshakeComplete = false
    private var greetingOperation: UUID?
    private var bleHasNotification = false
    private var tcpGreetingSeen = false
    private var tcpGreetingWaiter: CheckedContinuation<Void, Error>?
    private var tcpGreetingTimeout: Task<Void, Never>?
    private var approval: UCD2Message?
    private var stationEvents = LunaStationEvents()
    private var renewalEvents = LunaStationEvents()
    private var stationJoinedAt: MonotonicInstant?
    private var renewalFailure: ConnectionFailure?
    /// The clock a setup's waits run on.
    var clock: HostClock = .live
    private var receivedNonces = Set<Data>()
    private var lastVideoAt: Date?
    private struct Pending {
        let generation: Int
        let operation: UUID
        let continuation: CheckedContinuation<Data, Error>
        let encrypted: Bool
        var dispatched = true
        var writeCompleted = false
        var writer: Task<Void, Never>?
        var response: Result<Data, Error>?
        let timeout: Task<Void, Never>
    }
    private var pending: [UInt32: Pending] = [:]
    #if DEBUG
        /// Debug review harnesses only: the SIMULATED camera behind the control link.
        private var reviewCamera: LunaReviewCamera?
    #endif

    /// Existing-network mode serves a Mac/Simulator already on the camera AP.
    public init(
        useExistingNetwork: Bool = false, configuration: LunaIntegrationConfiguration = .init(),
        mediaIO: (any LunaMediaIO)? = nil, hotspot: CameraHotspotHost? = nil
    ) {
        existingNetwork = useExistingNetwork
        self.hotspot = hotspot
        self.configuration = configuration
        self.mediaIO = mediaIO
        store = LunaSecureStore(service: configuration.keychainService)
        bluetooth = LunaBluetooth(appName: configuration.appName)
        bluetooth.onCamera = { [weak self] camera in
            guard let self else { return }
            self.eventHandler?(
                .discovered(
                    MonitorCamera(
                        id: camera.id, name: camera.name, model: camera.model,
                        capabilities: self.capabilities)))
        }
        bluetooth.onData = { [weak self] in self?.receive($0, fromTCP: false) }
        bluetooth.onDisconnect = { [weak self] reason in self?.transportDropped(reason) }
        tcp.onData = { [weak self] in self?.receive($0, fromTCP: true) }
        tcp.onDisconnect = { [weak self] reason in self?.transportDropped(reason) }
    }

    /// Saved Wi-Fi for a camera id (Keychain). Used for the watcher Wi-Fi QR and rejoin.
    public func storedWiFi(cameraID: UUID) -> LunaStoredWiFi? {
        store.credentials(cameraID: cameraID)
    }

    /// Whether this run has heard the camera advertise (Bluetooth can reach it now).
    public func hasSeen(_ cameraID: UUID) -> Bool { bluetooth.hasSeen(cameraID) }

    /// Whether saved camera Wi-Fi exists for a camera that is not advertising.
    public func hasSavedWiFi(cameraID: UUID) -> Bool { store.credentials(cameraID: cameraID)?.verifiedSerial != nil }

    public func startScan() async throws {
        try Task.checkCancellation()
        emit(.scanning)
        if existingNetwork {
            guard isOnCameraNetwork else {
                throw ConnectionFailure.luna(
                    .notFound, "existing-network.absent",
                    "Join the Luna camera Wi-Fi on this device before opening the feed.")
            }
            eventHandler?(
                .discovered(
                    MonitorCamera(
                        id: Self.existingNetworkCameraID, name: LunaModel.familyName,
                        model: LunaModel.familyReportedName, capabilities: capabilities)))
            return
        }
        try await bluetooth.startScan()
    }

    public static let existingNetworkCameraID = UUID(
        uuidString: "B5BB58F0-02EC-4DBD-AC83-70329F77C144")!

    public func stopScan() { bluetooth.stopScan() }

    public func connect(to camera: MonitorCamera) async throws {
        try await connect(to: camera, route: .cameraWiFi(restoreAccessPoint: false))
    }

    /// Camera Wi-Fi (Bluetooth first, saved Wi-Fi as the fallback), or a Wi-Fi or hotspot setup:
    /// the camera joins that network over Bluetooth and this phone finds it there. A camera last
    /// reached on that network is opened at its address there first, without Bluetooth (LAN first).
    public func connect(to camera: MonitorCamera, route: LunaRoute) async throws {
        try await connect(to: camera, route: route, at: nil)
    }

    /// Opens the camera at `host` on `network`, LAN only (Kotlin `connect(id, at, on)`): this phone
    /// joins the network, the address is probed, the control link opens there with `host.serial`
    /// as the expected serial, and live view starts. No Bluetooth and no fallback: an address from
    /// another network, without a serial or held by another connection of this app
    /// (`stationHostsInUse`) is refused before this backend's connection or network changes, and
    /// one that is silent or answers as another camera fails the connect, so the caller (a
    /// Multiview member link) decides when to move the camera again. Throws `ConnectionFailure`.
    /// Hardware-untested.
    public func connect(to camera: MonitorCamera, at host: LunaStationHost, on network: LunaStationNetwork)
        async throws
    {
        try Task.checkCancellation()
        if let refusal = LunaStationOpen.refusal(host, on: network, inUse: stationHostsHeld) { throw refusal }
        try await connect(to: camera, route: .station(network), at: host)
    }

    /// The connect over `route`; `lanOnly` opens a Wi-Fi or hotspot setup's camera at that address
    /// only.
    private func connect(to camera: MonitorCamera, route: LunaRoute, at lanOnly: LunaStationHost?) async throws {
        try Task.checkCancellation()
        disconnect()
        generation += 1
        let token = generation
        reachableAt = nil
        cameraHost = LunaProtocol.defaultHost
        lastRoute = (camera.id, route)
        selected = camera
        identity = try store.identity()
        guard let identity else {
            throw ConnectionFailure.luna(
                .other, "identity.unavailable",
                "A camera authorization identity could not be created.")
        }
        credentials = nil
        deviceInformation = nil
        var expectedSerial = camera.savedSerial
        var localAddress: String? { LunaWiFi.localAddress }
        var controlOpen = false
        do {
            let stored = store.credentials(cameraID: camera.id)
            switch route {
            case .cameraWiFi(let restoreAccessPoint):
                if !existingNetwork {
                    // Bluetooth first whenever the camera advertises: it is quick once
                    // approved, and it wakes the camera Wi-Fi, which Luna turns off when idle.
                    // Saved Wi-Fi is the fallback for a camera that is not advertising. A camera
                    // a setup may have moved is asked back over Bluetooth.
                    if !restoreAccessPoint, !bluetooth.hasSeen(camera.id), let stored,
                        let serial = stored.verifiedSerial, expectedSerial == nil || expectedSerial == serial,
                        await quickJoin(stored, token: token)
                    {
                        try validate(token)
                        expectedSerial = serial
                        credentials = stored
                    } else {
                        try validate(token)
                        expectedSerial = try await bootstrapOverBluetooth(
                            camera: camera, identity: identity, token: token,
                            restoreAccessPoint: restoreAccessPoint)
                    }
                }
            case .station(let network):
                guard !existingNetwork else {
                    throw ConnectionFailure.luna(
                        .unsupported, "station.existing-network",
                        "Wi-Fi and hotspot setups need Bluetooth on a phone.", phase: .link)
                }
                if let lanOnly {
                    try await openAtStationHost(lanOnly, on: network, identity: identity, token: token)
                } else {
                    // LAN first: a camera last reached on this network is opened at its address
                    // there, without Bluetooth; only when it does not answer as this camera is it
                    // moved again.
                    let known = stationHosts[camera.id]
                    _ = try await LunaStationReconnect.run(
                        known: known, network: network, inUse: stationHostsHeld,
                        log: { [weak self] in self?.onLog?($0) },
                        direct: { known in
                            try await self.openAtStationHost(known, on: network, identity: identity, token: token)
                        },
                        move: {
                            try self.validate(token)
                            // The direct try's reachable time is no grace for the move's own link.
                            self.reachableAt = nil
                            try await self.moveAndFind(
                                camera: camera, identity: identity, network: network, token: token,
                                preferred: known.flatMap { $0.isOn(network) ? $0.host : nil })
                        })
                }
                try validate(token)
                controlOpen = true
                await startStationKeepAlive(network, token: token)
                try validate(token)
                if let serial = deviceInformation?.serial, !serial.isEmpty {
                    stationHosts[camera.id] = LunaStationHost(
                        network: network.ssid, hotspot: network.hotspot, host: cameraHost, serial: serial)
                }
            }
            try validate(token)
            if !controlOpen {
                emit(.openingVideo)
                try await openControl(
                    token: token, identity: identity, expectedSerial: expectedSerial,
                    localAddress: localAddress)
            }
            try validate(token)
            await refreshStatus()
            try validate(token)
            liveStartAttempted = true
            _ = try? await send(
                LunaProtocol.setAccessCameraFileState(LunaProtocol.shootingViewAccessState))
            try validate(token)
            _ = try await send(LunaProtocol.startLiveRequest)
            try validate(token)
            handshakeComplete = true
            onLocalNetworkEvidence?(.operationSucceeded)
            // On its own access point, the camera's address on a setup's network is gone.
            if case .cameraWiFi = route { stationHosts[camera.id] = nil }
            emit(.streaming)
            startStatusPoll(token: token)
        } catch {
            if token == generation {
                if (error as? ConnectionFailure)?.reason == .permission(.localNetwork) {
                    onLocalNetworkEvidence?(.policyDenied)
                }
                disconnect()
            }
            throw error
        }
    }

    /// Joins saved Wi-Fi. Only openControl can prove which camera answered.
    private func quickJoin(_ stored: LunaStoredWiFi, token: Int) async -> Bool {
        emit(.joiningWiFi)
        do {
            try await joinRetrying(stored, token: token, budget: .seconds(20))
            try validate(token)
            eventHandler?(.joinedWiFi(ssid: stored.ssid))
            return true
        } catch {
            onLog?(
                "luna: saved Wi-Fi join failed, falling back to Bluetooth: \(error.localizedDescription)"
            )
            return false
        }
    }

    /// The camera AP needs a few seconds (sometimes most of a minute) after the BLE
    /// handoff wakes it; the attempts and their timeout live in `LunaJoinAttempts`.
    private func joinRetrying(
        _ wifi: LunaStoredWiFi, token: Int, budget: Duration = .seconds(60)
    ) async throws {
        guard let hotspot else {
            try await joinRetrying(wifi, token: token, budget: budget, operations: nil)
            return
        }
        // One scope for the whole loop: a replacement connect retires this loop's queued
        // removals, and no retry reaches the OS while an earlier apply is still pending.
        try await hotspot.withAttempt({ [weak self] in self?.generation == token }) { [weak self] operations in
            guard let self else { throw CancellationError() }
            try await self.joinRetrying(wifi, token: token, budget: budget, operations: operations)
        }
    }

    private func joinRetrying(
        _ wifi: LunaStoredWiFi, token: Int, budget: Duration, operations: CameraHotspotOperations?
    ) async throws {
        let prefix = configuration.logPrefix
        let appName = configuration.appName
        try await LunaJoinAttempts.run(
            budget: budget,
            onCameraNetwork: { [weak self] in
                // Already on the camera subnet (auto-join, the operator joined in Settings, or
                // the operator answered the system Join alert late).
                guard LunaWiFi.localAddress != nil else { return false }
                let currentSSID = await LunaStationPath.currentSSID()
                guard currentSSID == nil || currentSSID == wifi.ssid else { return false }
                self?.noteReachable(token)
                return true
            },
            validate: { [weak self] in
                guard let self else { throw CancellationError() }
                try self.validate(token)
            },
            attemptStarts: { [weak self] attempt in
                guard attempt == 3 else { return }
                self?.eventHandler?(
                    .note(
                        "If this takes long, open Settings › Wi-Fi and join “\(wifi.ssid)”. \(appName) continues automatically."
                    ))
            },
            log: { [weak self] in self?.onLog?($0) },
            leave: { LunaWiFi.leave(ssid: wifi.ssid, remove: operations?.remove) },
            join: { [weak self] once, prompt in
                try await LunaWiFi.join(
                    wifi, joinOnce: once, logPrefix: prefix, apply: operations?.apply, prompt: prompt,
                    reachable: { [weak self] in self?.noteReachable(token) })
            })
    }

    private func bootstrapOverBluetooth(
        camera: MonitorCamera, identity: UUID, token: Int, restoreAccessPoint: Bool = false
    ) async throws -> String {
        let (serial, reply) = try await authorizeOverBluetooth(
            camera: camera, identity: identity, token: token)
        let saved = try saveCameraWiFi(reply, serial: serial, cameraID: camera.id)
        if restoreAccessPoint {
            // A setup may have left the camera on another network: its own access point first.
            onLog?("luna: asking the camera back onto its own Wi-Fi")
            _ = try await send(
                LunaProtocol.wifiModeRequest(
                    .accessPoint, countryCode: try? LunaProtocol.wifiCountryCode(response: reply)))
        }
        try validate(token)
        bluetooth.disconnect()
        sessionKey = nil
        receivedNonces.removeAll()
        emit(.joiningWiFi)
        try await joinRetrying(saved, token: token, budget: .seconds(120))
        try validate(token)
        eventHandler?(.joinedWiFi(ssid: saved.ssid))
        return serial
    }

    /// Reads and keeps the camera's own Wi-Fi from the credential read's reply.
    private func saveCameraWiFi(_ reply: Data, serial: String, cameraID: UUID) throws -> LunaStoredWiFi {
        let wifi = try LunaProtocol.wifiCredentials(response: reply)
        let saved = LunaStoredWiFi(ssid: wifi.ssid, password: wifi.password, serial: serial)
        try store.save(saved, cameraID: cameraID)
        credentials = saved
        return saved
    }

    /// Station mode over the encrypted Bluetooth session (`LunaStation.swift`): the camera leaves
    /// its access point, joins `network` and reports the result; the network then goes into its
    /// list. Returns the serial Bluetooth read and any address the camera reported.
    private func moveOverBluetooth(
        camera: MonitorCamera, identity: UUID, network: LunaStationNetwork, token: Int
    ) async throws -> (serial: String, address: String?) {
        try LunaStationJoin.check(network)
        let (serial, reply) = try await authorizeOverBluetooth(
            camera: camera, identity: identity, token: token)
        _ = try saveCameraWiFi(reply, serial: serial, cameraID: camera.id)
        let address = try await moveAuthorized(onto: network, credentials: reply, token: token)
        return (serial, address)
    }

    /// The move itself, on the authorized Bluetooth session: SET_WIFI_MODE station, the phone's
    /// details, the join (`LunaStationJoin`) and the camera's remembered network; Bluetooth then
    /// closes. `credentials` is the credential read's reply (the camera's region). Returns any
    /// address the camera reported.
    private func moveAuthorized(onto network: LunaStationNetwork, credentials reply: Data, token: Int)
        async throws -> String?
    {
        emit(.joiningWiFi)
        eventHandler?(.note("Moving the camera to “\(network.ssid)”…"))
        let country = try? LunaProtocol.wifiCountryCode(response: reply)
        _ = try await send(LunaProtocol.wifiModeRequest(.station, countryCode: country))
        try validate(token)
        _ = try? await send(
            LunaProtocol.phoneInfoRequest(
                .ios, manufacturer: "Apple", model: Self.deviceModel, osVersion: Self.osVersion))
        try validate(token)
        let join = LunaStationJoin(
            send: { [weak self] request in
                guard let self else { throw CancellationError() }
                _ = try await self.send(request)
            },
            events: stationEvents, clock: clock,
            checkCurrent: { [weak self] in
                guard let self else { throw CancellationError() }
                try self.validate(token)
            })
        let result: LunaStationJoinResult
        do {
            result = try await join.run(network)
        } catch let failure as ConnectionFailure {
            onLog?("luna: station join failed \(failure.code)")
            throw failure
        }
        try validate(token)
        stationJoinedAt = clock.now()
        onLog?("luna: station join \(result)")
        _ = try? await send(
            LunaProtocol.stationRememberRequest(ssid: network.ssid, password: network.password))
        try validate(token)
        bluetooth.disconnect()
        sessionKey = nil
        receivedNonces.removeAll()
        return result.address
    }

    // MARK: - Multiview station steps

    /// A Multiview add's first step (`LunaStationCommissioner`): this backend's connection ends,
    /// then Bluetooth reaches `camera`, the camera approves this phone (the operator may have to
    /// tap Allow) and the encrypted credential read runs. Returns the serial Bluetooth read; the
    /// authorized Bluetooth link stays open for `moveOntoStation(_:)` until `disconnect()`.
    /// Throws `ConnectionFailure` (Bluetooth closed). Hardware-untested.
    public func authorizeForStation(_ camera: MonitorCamera) async throws -> String {
        try Task.checkCancellation()
        guard !existingNetwork else {
            throw ConnectionFailure.luna(
                .unsupported, "station.existing-network",
                "Wi-Fi and hotspot setups need Bluetooth on a phone.", phase: .link)
        }
        disconnect()
        generation += 1
        let token = generation
        selected = camera
        identity = try store.identity()
        guard let identity else {
            throw ConnectionFailure.luna(
                .other, "identity.unavailable",
                "A camera authorization identity could not be created.")
        }
        do {
            let (serial, reply) = try await authorizeOverBluetooth(
                camera: camera, identity: identity, token: token)
            _ = try saveCameraWiFi(reply, serial: serial, cameraID: camera.id)
            try validate(token)
            stationAuthorization = (token, reply)
            return serial
        } catch {
            if token == generation { disconnect() }
            throw error
        }
    }

    /// A Multiview add's second step: the camera `authorizeForStation(_:)` authorized leaves its
    /// access point and joins `network` (the same requests, in the same order, as a Wi-Fi or
    /// hotspot setup's connect sends), then Bluetooth closes. This phone joins nothing and opens no
    /// control link: the caller finds the camera on the network. Returns any address the camera
    /// reported. Throws `ConnectionFailure` (Bluetooth closed). Hardware-untested.
    public func moveOntoStation(_ network: LunaStationNetwork) async throws -> String? {
        try Task.checkCancellation()
        guard let pending = stationAuthorization, pending.token == generation else {
            throw ConnectionFailure.luna(
                .other, "station.not-authorized",
                "The camera is not connected over Bluetooth. Add it again.", phase: .link)
        }
        stationAuthorization = nil
        do {
            try LunaStationJoin.check(network)
            return try await moveAuthorized(
                onto: network, credentials: pending.credentials, token: pending.token)
        } catch {
            if pending.token == generation { disconnect() }
            throw error
        }
    }

    /// Whether a Luna answers its control port at `host` on `network` (a greeting probe, as the
    /// station search sends): no session, no request. False when this phone is not on `network`.
    public func probeStation(_ host: String, on network: LunaStationNetwork) async -> Bool {
        guard let local = LunaStationPath.address(hotspot: network.hotspot, toward: host) else { return false }
        return await LunaStationPath.probe(host, local: local.address) == .camera
    }

    /// Asks the encoder for a keyframe on the open control link (a stalled picture's first step).
    public func requestKeyframe() async {
        guard isControlReady else { return }
        _ = try? await send(LunaProtocol.keyframeRequest, timeout: .seconds(2))
    }

    /// The camera at `known` on the setup's network, LAN only (`LunaStationOpen`): this phone on
    /// the network (no Bluetooth), the address probed, and the control link opened there with the
    /// serial its last connect proved. A host that is silent or answers as another camera throws,
    /// with its link closed before anything else is sent to it.
    private func openAtStationHost(
        _ known: LunaStationHost, on network: LunaStationNetwork, identity: UUID, token: Int
    ) async throws {
        try await LunaStationOpen.run(
            known, on: network, inUse: stationHostsHeld,
            join: {
                emit(.joiningWiFi)
                eventHandler?(.note("Reconnecting to the camera on “\(network.ssid)”…"))
                let local = try await joinStation(network, token: token)
                try validate(token)
                // A Mac on several networks dials the known host from the one that holds it.
                return LunaStationPath.address(hotspot: network.hotspot, toward: known.host)?.address ?? local.address
            },
            probe: { host, local in await LunaStationPath.probe(host, local: local) },
            open: { host, serial, local in
                try validate(token)
                cameraHost = host
                noteReachable(token)
                emit(.openingVideo)
                do {
                    try await openControl(
                        token: token, identity: identity, expectedSerial: serial, localAddress: local)
                } catch {
                    try validate(token)
                    if (error as? ConnectionFailure)?.reason == .wrongCamera {
                        onLog?("luna: another camera answered at the known address")
                    }
                    closeControlLink()
                    cameraHost = LunaProtocol.defaultHost
                    throw error
                }
            })
    }

    /// Hosts other connections of this app hold on a setup's network (`stationHostsInUse`).
    private var stationHostsHeld: Set<String> { stationHostsInUse?() ?? [] }

    /// The Bluetooth step: the camera moved onto the setup's network, this phone joined, and the
    /// camera searched for there (`preferred` first, after any address the camera reported). Ends
    /// with the control link open to the camera Bluetooth read.
    private func moveAndFind(
        camera: MonitorCamera, identity: UUID, network: LunaStationNetwork, token: Int, preferred: String?
    ) async throws {
        let moved = try await moveOverBluetooth(
            camera: camera, identity: identity, network: network, token: token)
        try validate(token)
        emit(.openingVideo)
        let local = try await joinStation(network, token: token)
        try validate(token)
        eventHandler?(.note("Finding the camera on “\(network.ssid)”…"))
        // Several cameras may share the network: a host whose serial is not this camera's is
        // closed and skipped, and the search goes on.
        // A Mac on Wi-Fi and Ethernet searches both, the joined network first.
        let networks = [local] + LunaStationPath.stationAddresses(hotspot: network.hotspot).filter { $0 != local }
        var budget = Duration.seconds(60)
        if let stationJoinedAt, LunaStationKeepAlive.needsRenewal(deviceInformation?.firmware),
            network.password.isEmpty
        {
            budget = max(.zero, LunaStationKeepAlive.lifetime - (clock.now() - stationJoinedAt)
                - LunaStationKeepAlive.responseBudget)
        }
        guard
            try await LunaStationPath.findRequestedCamera(
                on: networks, preferred: moved.address ?? preferred, budget: budget,
                excluding: stationHostsHeld,
                isCurrent: { [weak self] in self?.generation == token },
                open: { host, localAddress in
                    try validate(token)
                    cameraHost = host
                    noteReachable(token)
                    emit(.openingVideo)
                    do {
                        try await openControl(
                            token: token, identity: identity, expectedSerial: moved.serial,
                            localAddress: localAddress)
                    } catch let failure as ConnectionFailure where failure.reason == .wrongCamera {
                        try validate(token)
                        onLog?("luna: another camera answered on the setup's network; searching on")
                        closeControlLink()
                        cameraHost = LunaProtocol.defaultHost
                        throw failure
                    }
                }) != nil
        else {
            throw ConnectionFailure.luna(
                .notFound, "station.camera-not-found", Self.cameraNotFoundMessage(network),
                phase: .joiningNetwork)
        }
    }

    /// The station search ran out of time: the camera joined but this device never found it.
    static func cameraNotFoundMessage(_ network: LunaStationNetwork) -> String {
        #if targetEnvironment(macCatalyst)
            StationCopy.notFoundOnNetwork("“\(network.ssid)”", host: .mac)
        #else
            "The camera joined “\(network.ssid)”, but this phone could not find it there. Check that the network lets its devices reach each other, then connect again."
        #endif
    }

    /// This phone on the setup's network, through the app's hotspot owner when it has one.
    private func joinStation(_ network: LunaStationNetwork, token: Int) async throws
        -> LunaStationPath.Address
    {
        let prefix = configuration.logPrefix
        guard let hotspot, !network.hotspot else {
            return try await LunaStationPath.joinPhone(to: network, logPrefix: prefix, apply: nil)
        }
        var joined: LunaStationPath.Address?
        try await hotspot.withAttempt({ [weak self] in self?.generation == token }) { operations in
            joined = try await LunaStationPath.joinPhone(
                to: network, logPrefix: prefix, apply: operations.apply)
        }
        guard let joined else { throw CancellationError() }
        return joined
    }

    static let osVersion: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion)"
    }()

    static let deviceModel: String = {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()

    /// Bluetooth through the camera's approval and the encrypted credential read: the verified
    /// serial and the read's reply (the camera's own Wi-Fi and its region).
    private func authorizeOverBluetooth(camera: MonitorCamera, identity: UUID, token: Int)
        async throws -> (serial: String, credentials: Data)
    {
        try validate(token)
        try await reachOverBluetooth(cameraID: camera.id, name: camera.name, token: token)
        let result = try await authorizeLink(identity: identity, token: token)
        try validate(token)
        let saved = store.credentials(cameraID: camera.id)?.verifiedSerial
        if let expected = camera.savedSerial ?? saved, result.serial != expected {
            throw ConnectionFailure.lunaSerialMismatch
        }
        return result
    }

    /// The camera's Bluetooth link, up once its first notification arrived (or after 5 s).
    /// `reports` false keeps the connect phases out of it (a return to the access point).
    private func reachOverBluetooth(cameraID: UUID, name: String, token: Int, reports: Bool = true)
        async throws
    {
        if reports { emit(.connecting) }
        onLog?("luna: BLE connect \(name)")
        try await bluetooth.connect(id: cameraID)
        try validate(token)
        let greetingDeadline = Date().addingTimeInterval(5)
        while !bleHasNotification, Date() < greetingDeadline {
            try validate(token)
            try await Task.sleep(for: .milliseconds(50))
        }
        try validate(token)
    }

    /// On the Bluetooth link: the camera's identity, the encrypted session, this phone's approval
    /// and the encrypted credential read. `reports` false keeps the connect phases and the camera
    /// information out of it (a return to the access point is no connection).
    private func authorizeLink(identity: UUID, token: Int, reports: Bool = true)
        async throws -> (serial: String, credentials: Data)
    {
        let result = try await bluetoothAuthorization(token: token, reports: reports).run(identity: identity)
        try validate(token)
        return result
    }

    /// The authorization over this backend's Bluetooth link (`authorizeLink`).
    private func bluetoothAuthorization(token: Int, reports: Bool) -> LunaBluetoothAuthorization {
        LunaBluetoothAuthorization(
            send: { [weak self] request in
                guard let self else { throw CancellationError() }
                try self.validate(token)
                let reply = try await self.send(request)
                try self.validate(token)
                return reply
            },
            agreed: { [weak self] key in
                guard self?.generation == token else { return }
                self?.sessionKey = key
            },
            awaitApproval: { [weak self] identity in
                guard let self else { throw CancellationError() }
                try self.validate(token)
                try await self.waitForApproval(identity: identity)
                try self.validate(token)
            },
            appName: configuration.appName,
            phase: { [weak self] phase in if reports, self?.generation == token { self?.emit(phase) } },
            identified: { [weak self] info in
                guard reports, let self, self.generation == token else { return }
                self.deviceInformation = info
                self.onDeviceInformation?(info)
                self.eventHandler?(.information(CameraInformation(model: info.model, firmware: info.firmware)))
            })
    }

    /// Records when this connect first held its camera network address: the Local Network
    /// denial deadline counts from here, not from the later control link start.
    private func noteReachable(_ token: Int) {
        guard token == generation, reachableAt == nil else { return }
        reachableAt = .now
        onLog?("luna: camera network reachable")
    }

    private func openControl(
        token: Int, identity: UUID, expectedSerial: String?, localAddress: String?
    ) async throws {
        try validate(token)
        isTCP = true
        counter = LunaRequestCounter()
        let reachableFor = reachableAt.map { ContinuousClock.now - $0 } ?? .zero
        let seconds = Double(reachableFor.components.seconds)
            + Double(reachableFor.components.attoseconds) / 1e18
        onLog?("luna: control link starts \(String(format: "%.1f", seconds)) s after the network was reachable")
        try await tcp.connect(
            host: cameraHost, port: LunaProtocol.defaultPort,
            localAddress: localAddress, reachableFor: reachableFor)
        try validate(token)
        try await tcp.send(LunaProtocol.tcpPreface)
        try validate(token)
        try await waitForTCPGreeting()
        try validate(token)
        startHeartbeat(token: token)
        let info = try LunaProtocol.deviceInformation(
            response: await send(LunaProtocol.deviceInformationRequest(includeSerial: true)))
        try validate(token)
        guard info.lunaModel != nil else {
            throw ConnectionFailure.luna(
                .wrongCamera, "wifi.not-luna", "The Wi-Fi device is not a supported Luna camera.",
                phase: .negotiating)
        }
        if let expectedSerial, info.serial != expectedSerial { throw ConnectionFailure.lunaSerialMismatch }
        if let saved = selected?.savedSerial, info.serial != saved { throw ConnectionFailure.lunaSerialMismatch }
        deviceInformation = info
        onDeviceInformation?(info)
        eventHandler?(.information(CameraInformation(model: info.model, firmware: info.firmware)))
        let authorization = try LunaProtocol.authorizationStatus(
            response: await send(LunaProtocol.authorizationCheck(identity: identity)))
        try validate(token)
        guard authorization == .authorized else {
            // Saved Wi-Fi reached the camera but this install is not approved (reset,
            // or another phone owns it). Forget the shortcut so the next try asks over BLE.
            if let id = selected?.id { store.forget(cameraID: id) }
            throw ConnectionFailure.luna(
                .notApproved, "approval.missing",
                "The camera has not approved this iPhone yet. Connect again and accept the request on the camera's screen.",
                phase: .awaitingApproval)
        }
    }

    /// Closes a control link that reached another camera on a shared network: nothing more is
    /// sent to it, and this connect goes on as before the link opened.
    private func closeControlLink() {
        heartbeat?.cancel()
        heartbeat = nil
        stationKeepAlive?.cancel()
        stationKeepAlive = nil
        renewalEvents.clear()
        renewalEvents = LunaStationEvents()
        renewalFailure = nil
        tcp.disconnect()
        failPending(CancellationError())
        isTCP = false
        tcpGreetingSeen = false
        tcpParser = try! UCD2Reassembler()
        counter = LunaRequestCounter()
    }

    #if DEBUG
        /// Debug review harnesses only: `camera` stands behind the control link as a connected,
        /// approved camera (`isControlReady`) and answers every request, so the session and media
        /// service this backend opens run for real without a network. `disconnect()` drops it.
        public func connect(review camera: LunaReviewCamera) {
            disconnect()
            reviewCamera = camera
            isTCP = true
            handshakeComplete = true
        }
    #endif

    public func disconnect() {
        #if DEBUG
            reviewCamera = nil
        #endif
        session?.retireCommandSource()
        connectedMedia?.retire()
        generation += 1
        handshakeComplete = false
        heartbeat?.cancel()
        heartbeat = nil
        statusPoll?.cancel()
        statusPoll = nil
        stationKeepAlive?.cancel()
        stationKeepAlive = nil
        renewalEvents.clear()
        renewalEvents = LunaStationEvents()
        renewalFailure = nil
        if liveStartAttempted,
            let frame = try? LunaProtocol.stopLiveRequest.plainFrame(
                identifier: counter.nextIdentifier(), sequence: counter.nextSequence())
        {
            tcp.sendBeforeClosing(frame.raw)
        } else {
            tcp.disconnect()
        }
        liveStartAttempted = false
        isTCP = false
        tcpGreetingSeen = false
        bleHasNotification = false
        bluetooth.disconnect()
        sessionKey = nil
        stationAuthorization = nil
        receivedNonces.removeAll()
        bleParser = try! UCD2Reassembler(maximumFrameSize: 1024 * 1024)
        tcpParser = try! UCD2Reassembler()
        failPending(CancellationError())
        counter = LunaRequestCounter()
        approval = nil
        stationEvents.clear()
        stationEvents = LunaStationEvents()
        stationJoinedAt = nil
        lastVideoAt = nil
        emit(.idle)
    }

    /// This phone's Personal Hotspot is up (the setup wizard's Hotspot page).
    public static var phoneHotspotActive: Bool { LunaStationPath.address(hotspot: true) != nil }

    /// This phone's Wi-Fi name; nil when iOS withholds it (no location permission) or off Wi-Fi.
    public static func phoneWiFiName() async -> String? { await LunaStationPath.currentSSID() }

    /// Wi-Fi and hotspot setups this phone keeps (the setup wizard's saved networks), oldest first.
    public func savedStations() -> [LunaStationNetwork] { store.stations() }

    public func stationPassword(for network: String, hotspot: Bool) -> String? {
        store.stationPassword(ssid: network, hotspot: hotspot)
    }

    public func saveStation(_ network: LunaStationNetwork) {
        do { try store.save(network) } catch { onLog?("luna: station setup not saved: \(error)") }
    }

    public func forget(cameraID: UUID) {
        store.forget(cameraID: cameraID)
        stationHosts[cameraID] = nil
        if selected?.id == cameraID { credentials = nil }
    }

    /// Where the camera was last reached on a Wi-Fi or hotspot setup's network; nil when it was
    /// not, or has since gone back to its own Wi-Fi.
    public func stationHost(for cameraID: UUID) -> LunaStationHost? { stationHosts[cameraID] }

    /// Hands back an address kept elsewhere (a Multiview journal), or drops it with nil. The next
    /// connect over that setup opens the camera there first and still checks its serial.
    public func rememberStationHost(_ host: LunaStationHost?, for cameraID: UUID) {
        stationHosts[cameraID] = host
    }

    /// Asks the camera back onto its own Wi-Fi over Bluetooth, as Multiview's close does for a
    /// camera it moved onto a shared network: authorize, SET_WIFI_MODE 147 for access point mode,
    /// disconnect. This backend's own connection ends first; nothing else is sent, so no recording
    /// is stopped, and this phone joins no network. One try: a `.deferred` result may be tried
    /// again (`LunaAccessPointReturn.retrying`). Throws only `CancellationError`, as when a newer
    /// connect starts meanwhile. Hardware-untested.
    public func returnToAccessPoint(cameraID: UUID) async throws -> LunaAccessPointReturn {
        try Task.checkCancellation()
        guard !existingNetwork else { return .failed(LunaAccessPointReturn.unsupported) }
        disconnect()
        generation += 1
        let token = generation
        guard let identity = try? store.identity() else {
            return .failed(LunaAccessPointReturn.notAuthorized)
        }
        var authorization = bluetoothAuthorization(token: token, reports: false)
        let send = authorization.send
        authorization.send = { [weak self] request in
            guard let self else { throw CancellationError() }
            try self.validate(token)
            return try await send(request)
        }
        let restore = LunaAccessPointRestore(
            link: { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.reachOverBluetooth(
                    cameraID: cameraID, name: cameraID.uuidString, token: token, reports: false)
            },
            authorization: authorization, identity: identity,
            close: { [weak self] in
                guard let self, self.generation == token else { return }
                self.bluetooth.disconnect()
                self.sessionKey = nil
                self.receivedNonces.removeAll()
                self.bleHasNotification = false
                self.approval = nil
                self.bleParser = try! UCD2Reassembler(maximumFrameSize: 1024 * 1024)
                self.counter = LunaRequestCounter()
            })
        let result = try await restore.run()
        onLog?("luna: return to access point \(result.failure?.code ?? "done")")
        if result == .returned { stationHosts[cameraID] = nil }
        return result
    }

    public func leaveCameraNetwork() {
        disconnect()
        if let credentials { leaveNetwork(ssid: credentials.ssid) }
    }

    /// Leaves `ssid` through this backend's hotspot owner (the direct call without one). Queued
    /// behind a still pending apply, the removal runs only if no newer connect started first.
    public func leaveNetwork(ssid: String, isCurrent: @escaping CameraNetworkIsCurrent = { true }) {
        guard let hotspot else {
            if isCurrent() { LunaWiFi.leave(ssid: ssid) }
            return
        }
        let retired = generation
        LunaWiFi.leave(ssid: ssid) { [weak self] ssid in
            hotspot.remove(ssid) { self?.generation == retired && isCurrent() }
        }
    }

    public func rejoinCameraNetwork() async throws {
        guard let selected else { return }
        try await connect(to: selected, route: reconnectRoute(for: selected.id))
    }

    /// The route a reconnect of this camera takes: the Wi-Fi or hotspot setup its latest connect
    /// used, otherwise camera Wi-Fi.
    public func reconnectRoute(for cameraID: UUID) -> LunaRoute {
        if let lastRoute, lastRoute.camera == cameraID, case .station = lastRoute.route {
            return lastRoute.route
        }
        return .cameraWiFi(restoreAccessPoint: false)
    }

    /// Restart the HEVC stream on the open control socket (media return, stall repair).
    public func restartLive() async throws {
        guard isControlReady else { return }
        _ = try? await send(LunaProtocol.stopLiveRequest)
        _ = try? await send(
            LunaProtocol.setAccessCameraFileState(LunaProtocol.shootingViewAccessState))
        _ = try await send(LunaProtocol.startLiveRequest)
    }

    /// Stop live video while the socket stays open (media browsing over HTTP).
    public func pauseLive() async {
        guard isControlReady else { return }
        _ = try? await send(LunaProtocol.stopLiveRequest)
    }

    public var secondsSinceVideo: TimeInterval? {
        lastVideoAt.map { Date().timeIntervalSince($0) }
    }

    // MARK: - Session

    /// A new OpenCineCore session for the next connection. The previous one closes as replaced.
    public func openSession() -> LunaCameraSession {
        connectedMedia?.retire()
        connectedMedia = nil
        let previous = session
        let next = LunaCameraSession(
            send: { [weak self] request in
                guard let self else { throw ConnectionFailure.lunaLinkClosed }
                return try await self.send(request)
            },
            sendWithin: { [weak self] request, timeout in
                guard let self else { throw ConnectionFailure.lunaLinkClosed }
                return try await self.send(request, timeout: timeout)
            },
            functionMode: { [weak self] in
                self?.functionMode ?? LunaFunctionMode.normalVideo.rawValue
            },
            readSettings: { [weak self] in await self?.refreshSettings() },
            readCapture: { [weak self] in await self?.refreshCapture() },
            sendAdmitted: { [weak self] build, admission, didDispatch in
                guard let self else { throw LunaCommandAdmissionError.expired }
                return try await self.sendAdmitted(
                    build, admission: admission, didDispatch: didDispatch)
            },
            sendAdmittedWithin: { [weak self] build, admission, timeout, didDispatch in
                guard let self else { throw LunaCommandAdmissionError.expired }
                return try await self.sendAdmitted(
                    build, admission: admission, timeout: timeout,
                    didDispatch: didDispatch)
            }, backendCapabilities: { [weak self] in self?.capabilities })
        next.configureLens(zoomDomain: 1...(connectedModel?.maximumZoom ?? LunaProtocol.maximumZoomScale))
        session = next
        previous?.close(.replaced)
        if isControlReady { next.linkChanged(.streaming, serial: deviceInformation?.serial) }
        return next
    }

    private func emit(_ phase: CameraConnectionPhase) {
        session?.linkChanged(phase, serial: deviceInformation?.serial)
        eventHandler?(.phase(phase))
    }

    private func deliver(_ status: LunaDeviceStatus) {
        if let mode = status.shootingMode?.functionMode { functionMode = mode.rawValue }
        session?.ingest(device: status)
        onDeviceStatus?(status)
    }

    private func deliver(_ settings: LunaPhotographySettings) {
        session?.ingest(settings: settings)
        onSettings?(settings)
    }

    private func deliver(_ capture: LunaCaptureStatus) {
        session?.ingest(capture: capture)
        onCapture?(capture)
    }

    // MARK: - Status

    /// One full read: device status, video settings for the active mode, capture state.
    public func refreshStatus() async {
        guard isTCP else { return }
        let token = generation
        if let body = try? await send(LunaProtocol.statusRequest()), token == generation,
            let status = try? LunaDeviceStatus(response: body)
        {
            deliver(status)
        }
        guard token == generation, renewalFailure == nil else { return }
        await refreshShootingMode()
        guard token == generation, renewalFailure == nil else { return }
        await refreshSettings()
        guard token == generation, renewalFailure == nil else { return }
        await refreshRemainingTime()
        guard token == generation, renewalFailure == nil else { return }
        await refreshCapture()
    }

    /// Device options 40/41: which shooting mode (and so which settings bank) is active.
    public func refreshShootingMode() async {
        let token = generation
        guard isTCP, let body = try? await send(LunaProtocol.shootingModeRequest()),
            token == generation, let status = try? LunaDeviceStatus(response: body)
        else { return }
        deliver(status)
    }

    public func refreshSettings() async {
        let token = generation
        guard isTCP else { return }
        if let body = try? await send(
            LunaProtocol.getPhotographyOptions(Self.settingTypes, mode: functionMode)),
            token == generation, let settings = try? LunaPhotographySettings(response: body)
        {
            deliver(settings)
        }
    }

    /// Photography option 99 for the active mode: remaining record time per card, as the
    /// official app polls it. The reply carries only option 99, so other settings stay.
    func refreshRemainingTime() async {
        let token = generation
        guard isTCP,
            let body = try? await send(LunaProtocol.remainingTimeRequest(functionMode: functionMode)),
            token == generation, let settings = try? LunaPhotographySettings(response: body)
        else { return }
        deliver(settings)
    }

    /// Capture state (cmd 15): recording and the record timer.
    public func refreshCapture() async {
        let token = generation
        guard isTCP, let body = try? await send(LunaProtocol.captureStatusRequest),
            token == generation, let capture = try? LunaCaptureStatus(captureStatusResponse: body)
        else { return }
        deliver(capture)
    }

    /// Every photography type the monitor shows.
    public static let settingTypes: [UInt32] = [
        6, 7, 18, 20, 21, 24, 31, 33, 35, 39, 40, 43, 46, 53, 72, 73, 91, 92, 93, 100, 104,
    ]

    /// While the control link on a setup's network is open, the camera is asked to stay on it.
    private func startStationKeepAlive(_ network: LunaStationNetwork, token: Int) async {
        stationKeepAlive?.cancel()
        // Queue the first renewal ahead of the optional status reads. A connection
        // with renewal disabled also releases this gate, without sending anything.
        let (started, signal) = AsyncStream<Void>.makeStream()
        let keepAlive = LunaStationKeepAlive(
            send: { [weak self] request in
                signal.finish()
                guard let self else { throw CancellationError() }
                try self.validate(token)
                _ = try await self.send(request)
            },
            clock: clock,
            isCurrent: { [weak self] in
                guard let self else { return false }
                return token == self.generation && self.isTCP
            },
            log: { [weak self] in self?.onLog?($0) },
            events: renewalEvents, joinedAt: stationJoinedAt,
            recover: { [weak self] in
                guard let self, token == self.generation, self.isTCP else { return }
                let failure = ConnectionFailure.luna(
                    .linkLost, "station.renewal-failed",
                    "The camera could not confirm its Wi-Fi connection. Reconnect to the camera.")
                self.renewalFailure = failure
                self.transportDropped(failure.message)
            })
        let firmware = deviceInformation?.firmware
        stationKeepAlive = Task { [weak self] in
            defer { signal.finish() }
            await keepAlive.run(network, firmware: firmware) { warning in
                self?.onLog?("luna: \(warning)")
                self?.eventHandler?(.note(warning))
            }
        }
        for await _ in started {}
    }

    private func startStatusPoll(token: Int) {
        statusPoll?.cancel()
        statusPoll = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, token == self.generation, self.isTCP else { return }
                tick += 1
                // Capture state every second (record timer); battery/storage every 5 s.
                await self.refreshCapture()
                guard !Task.isCancelled, token == self.generation else { return }
                if tick % 5 == 0,
                    let body = try? await self.send(LunaProtocol.statusRequest()),
                    let status = try? LunaDeviceStatus(response: body)
                {
                    guard token == self.generation else { return }
                    self.deliver(status)
                }
                guard !Task.isCancelled, token == self.generation else { return }
                if tick % 5 == 0 { await self.refreshRemainingTime() }
            }
        }
    }

    // MARK: - Requests

    /// Send one request and return the camera's 200 body. Throws on 500 or timeout.
    @discardableResult
    public func send(_ request: LunaRequest, timeout: Duration = .seconds(8)) async throws -> Data {
        try await send(
            request, timeout: timeout, suppliedAdmission: nil, build: nil, didDispatch: nil)
    }

    private func sendAdmitted(
        _ build: @escaping LunaCommandRequestBuilder,
        admission: LunaCommandAdmission, timeout: Duration = .seconds(8),
        didDispatch: @escaping LunaCommandDidDispatch
    ) async throws -> Data {
        try admission.require(owner: session?.commandOwner)
        let request = try build()
        return try await send(
            request, timeout: timeout, suppliedAdmission: admission,
            build: build, didDispatch: didDispatch)
    }

    private func encodeRequest(_ request: LunaRequest, identifier id: UInt32, sequence: UInt8)
        throws -> UCD2Frame
    {
        if request.requiresEncryption {
            guard let key = sessionKey else {
                throw ConnectionFailure.luna(
                    .linkLost, "session.not-encrypted",
                    "The encrypted camera session is not established.")
            }
            let payload = try request.message(identifier: id).payload
            let aad = try UCD2Frame.scheme3AssociatedData(
                sequence: sequence, plaintextLength: payload.count)
            let box = try AES.GCM.seal(payload, using: key, authenticating: aad)
            return try UCD2Frame.scheme3(
                sequence: sequence, ciphertext: box.ciphertext, nonce: Data(box.nonce), tag: box.tag
            )
        }
        return try request.plainFrame(identifier: id, sequence: sequence)
    }

    private func send(
        _ request: LunaRequest, timeout: Duration,
        suppliedAdmission admission: LunaCommandAdmission?, build: LunaCommandRequestBuilder?,
        didDispatch: LunaCommandDidDispatch?
    ) async throws -> Data {
        try Task.checkCancellation()
        if let admission { try admission.require(owner: session?.commandOwner) }
        #if DEBUG
            if let reviewCamera {
                let current = try build?() ?? request
                didDispatch?()
                return try reviewCamera.answer(current)
            }
        #endif
        guard isTCP || !request.requiresEncryption || sessionKey != nil else {
            throw ConnectionFailure.lunaLinkClosed
        }
        let requestGeneration = generation
        let operation = UUID()
        let id = counter.nextIdentifier()
        let sequence = counter.nextSequence()
        // Nil/direct framing still happens before scheduling, as it did before admission.
        let directFrame =
            admission == nil ? try encodeRequest(request, identifier: id, sequence: sequence) : nil
        let useTCP = isTCP
        let tcpSource = admission == nil ? nil : tcp.commandSource
        let bluetoothSource = admission == nil ? nil : bluetooth.commandSource
        let code = request.wireCode
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Data, Error>) in
                let expires = clock.now() + timeout
                let timer = Task { [weak self, clock] in
                    let remaining = expires - clock.now()
                    if remaining > .zero { try? await clock.sleep(remaining) }
                    guard !Task.isCancelled, let self,
                        let entry = self.takePending(
                            id, generation: requestGeneration, operation: operation)
                    else { return }
                    entry.continuation.resume(
                        throwing: ConnectionFailure.luna(
                            .timedOut, "command.timeout",
                            "The camera did not answer command \(code)."))
                }
                pending[id] = Pending(
                    generation: requestGeneration, operation: operation,
                    continuation: continuation, encrypted: request.requiresEncryption,
                    dispatched: admission == nil,
                    timeout: timer)
                pending[id]?.writer = Task { [weak self] in
                    guard !Task.isCancelled, let self, requestGeneration == self.generation,
                        self.pending[id]?.operation == operation, self.isTCP == useTCP
                    else { return }
                    do {
                        if let admission {
                            try admission.require(owner: self.session?.commandOwner)
                            guard self.isTCP == useTCP, let build, let didDispatch,
                                let waiting = self.pending[id],
                                waiting.generation == requestGeneration,
                                waiting.operation == operation
                            else { throw LunaCommandAdmissionError.expired }
                            let currentRequest = try build()
                            let frame = try self.encodeRequest(
                                currentRequest, identifier: id, sequence: sequence)
                            let entered: LunaCommandDidDispatch = { [weak self] in
                                guard let self, self.generation == requestGeneration,
                                    var entry = self.pending[id],
                                    entry.generation == requestGeneration,
                                    entry.operation == operation
                                else { return }
                                entry.dispatched = true
                                self.pending[id] = entry
                                didDispatch()
                            }
                            if useTCP, let tcpSource {
                                try await self.tcp.send(
                                    frame.raw, admission: admission,
                                    source: tcpSource, didDispatch: entered)
                            } else if !useTCP, let bluetoothSource {
                                try await self.bluetooth.write(
                                    frame.raw, operation: operation, admission: admission,
                                    source: bluetoothSource, didDispatch: entered)
                            } else {
                                throw LunaCommandAdmissionError.expired
                            }
                        } else if self.isTCP, let directFrame {
                            try await self.tcp.send(directFrame.raw)
                        } else {
                            guard let directFrame else { throw ConnectionFailure.lunaLinkClosed }
                            try await self.bluetooth.write(directFrame.raw, operation: operation)
                        }
                        if var entry = self.pending[id], entry.generation == requestGeneration,
                            entry.operation == operation
                        {
                            entry.writeCompleted = true
                            self.pending[id] = entry
                            self.finishPendingIfComplete(
                                id, generation: requestGeneration, operation: operation)
                        }
                    } catch {
                        if let entry = self.takePending(
                            id, generation: requestGeneration, operation: operation)
                        {
                            entry.continuation.resume(throwing: error)
                        }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if let entry = self?.takePending(
                    id, generation: requestGeneration, operation: operation)
                {
                    entry.continuation.resume(throwing: CancellationError())
                }
            }
        }
    }

    private func validate(_ token: Int) throws {
        try Task.checkCancellation()
        guard token == generation else { throw CancellationError() }
        if let renewalFailure { throw renewalFailure }
    }

    private func takePending(_ id: UInt32, generation: Int, operation: UUID) -> Pending? {
        guard let entry = pending[id], entry.generation == generation, entry.operation == operation
        else { return nil }
        pending.removeValue(forKey: id)
        entry.timeout.cancel()
        if !entry.writeCompleted {
            entry.writer?.cancel()
            // Retire an in-flight BLE chunk on this actor before resuming the caller.
            bluetooth.cancelWrite(operation)
        }
        return entry
    }

    private func finishPendingIfComplete(_ id: UInt32, generation: Int, operation: UUID) {
        guard let candidate = pending[id], candidate.generation == generation,
            candidate.operation == operation, candidate.dispatched, candidate.writeCompleted,
            let response = candidate.response,
            let entry = takePending(id, generation: generation, operation: operation)
        else { return }
        entry.continuation.resume(with: response)
    }

    private func receive(_ data: Data, fromTCP: Bool) {
        guard fromTCP == isTCP else { return }
        if !fromTCP, !data.isEmpty { bleHasNotification = true }
        let frames = fromTCP ? tcpParser.feed(data) : bleParser.feed(data)
        for frame in frames {
            do {
                if frame.type == UCD2Frame.heartbeatType, fromTCP {
                    tcpGreetingSeen = true
                    tcpGreetingTimeout?.cancel()
                    tcpGreetingTimeout = nil
                    let waiter = tcpGreetingWaiter
                    tcpGreetingWaiter = nil
                    greetingOperation = nil
                    waiter?.resume()
                    continue
                }
                if frame.type == UCD2Frame.mediaType, fromTCP {
                    guard liveStartAttempted else { continue }
                    let media = try LunaMediaPacket(frame: frame)
                    mediaSubtypeStats[media.subtype, default: (0, Data())].count += 1
                    mediaSubtypeStats[media.subtype]?.last = media.bytes.prefix(64)
                    if let video = media.hevcAnnexB {
                        lastVideoAt = Date()
                        eventHandler?(
                            .videoAccessUnit(video, timestampMilliseconds: media.timestamp))
                    } else if let imu = media.imuSamples, !imu.isEmpty {
                        onIMU?(imu)
                    } else if let track = media.trackFrame, track != lastTrackFrame {
                        if track.rawState != lastTrackFrame?.rawState {
                            onLog?("luna: track state \(track.rawState)")
                        }
                        lastTrackFrame = track
                        onTrackFrame?(track)
                    }
                    continue
                }
                guard frame.type == UCD2Frame.messageType else { continue }
                let message: UCD2Message
                if frame.isScheme3Encrypted {
                    guard let sessionKey else {
                        throw ConnectionFailure.luna(
                            .other, "session.unexpected-encrypted",
                            "An encrypted camera message arrived outside its authorized session.")
                    }
                    let envelope = try frame.scheme3Envelope()
                    guard !receivedNonces.contains(envelope.nonce) else { continue }
                    let box = try AES.GCM.SealedBox(
                        nonce: AES.GCM.Nonce(data: envelope.nonce),
                        ciphertext: envelope.ciphertext, tag: envelope.tag)
                    let plaintext = try AES.GCM.open(
                        box, using: sessionKey, authenticating: envelope.associatedData)
                    receivedNonces.insert(envelope.nonce)
                    message = try UCD2Message(payload: plaintext)
                } else {
                    guard let plain = try frame.plainMessage() else { continue }
                    message = plain
                }
                if message.code == 8209 || message.code == 8228 {
                    if !fromTCP { approval = message }
                    continue
                }
                if message.code == LunaProtocol.stationJoinResultCode {
                    if let result = try? LunaProtocol.stationJoinResult(message.body) {
                        (fromTCP ? renewalEvents : stationEvents).post(.result(result))
                    }
                    continue
                }
                if message.code == LunaProtocol.cameraWiFiStartedCode, !fromTCP {
                    stationEvents.post(.wiFiStarted)
                }
                if message.code >= 8192 {
                    handleNotification(message)
                    continue
                }
                guard
                    message.code == 200 || message.code == 500
                        || message.code == LunaProtocol.wifiBusySwitchingCode,
                    var waiting = pending[message.identifier], waiting.generation == generation,
                    waiting.dispatched,
                    waiting.response == nil
                else { continue }
                do {
                    waiting.response = .success(try message.successfulResponseBody(
                        for: message.identifier, encrypted: frame.isScheme3Encrypted,
                        requiresEncryption: waiting.encrypted))
                } catch {
                    onLog?(
                        "luna: reply \(message.identifier) code=\(message.code) contentType=\(message.contentType) reserved=\(message.reserved) bytes=\(message.body.count) rejected: \(error)"
                    )
                    waiting.response = .failure(error)
                }
                // A refusal (including a retryable 505) may also precede the final native ACK.
                pending[message.identifier] = waiting
                finishPendingIfComplete(
                    message.identifier, generation: generation, operation: waiting.operation)
            } catch {
                onLog?("luna: undecodable frame \(error.localizedDescription)")
            }
        }
    }

    private func handleNotification(_ message: UCD2Message) {
        guard let note = try? LunaNotification(message: message) else { return }
        switch note {
        case .captureStatus(let capture):
            deliver(capture)
        case .photographyChanged(let settings):
            deliver(settings)
        case .subMode, .storage, .battery, .batteryLow:
            // The notice carries a partial view; re-read the whole status.
            Task { [weak self] in
                guard let self, self.isTCP,
                    let body = try? await self.send(LunaProtocol.statusRequest()),
                    let status = try? LunaDeviceStatus(response: body)
                else { return }
                self.deliver(status)
                await self.refreshShootingMode()
                await self.refreshSettings()
            }
        default:
            break
        }
        onNotification?(note)
    }

    private func waitForTCPGreeting() async throws {
        if tcpGreetingSeen { return }
        let token = generation
        let operation = UUID()
        greetingOperation = operation
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                tcpGreetingWaiter = continuation
                tcpGreetingTimeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(8))
                    guard !Task.isCancelled, let self, self.generation == token,
                        self.greetingOperation == operation, let waiter = self.tcpGreetingWaiter
                    else { return }
                    self.tcpGreetingWaiter = nil
                    self.greetingOperation = nil
                    waiter.resume(
                        throwing: ConnectionFailure.luna(
                            .timedOut, "video.greeting-timeout",
                            "The camera did not complete the video connection greeting.",
                            phase: .negotiating))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.greetingOperation == operation
                else { return }
                self.failPending(CancellationError())
            }
        }
    }

    private func waitForApproval(identity: UUID) async throws {
        let token = generation
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            try validate(token)
            if let approval {
                try LunaProtocol.validateAuthorizationNotification(approval)
                return
            }
            let status = try LunaProtocol.authorizationStatus(
                response: await send(LunaProtocol.authorizationCheck(identity: identity)))
            if status == .authorized { return }
            if status != .approvalRequired { throw ConnectionFailure.lunaHeldElsewhere }
            try await Task.sleep(for: .milliseconds(400))
        }
        throw ConnectionFailure.luna(
            .notApproved, "approval.timeout",
            "Approval timed out. Connect again and tap Allow on the camera's screen.",
            phase: .awaitingApproval)
    }

    private func startHeartbeat(token: Int) {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(LunaProtocol.heartbeatInterval))
                    guard let self, token == self.generation else { return }
                    let frame = try LunaProtocol.heartbeat(sequence: self.counter.nextSequence())
                    try await self.tcp.send(frame.raw)
                } catch {
                    if !Task.isCancelled {
                        self?.transportDropped(
                            "The camera stopped responding to the live connection.")
                    }
                    return
                }
            }
        }
    }

    private func transportDropped(_ reason: String) {
        failPending(ConnectionFailure.luna(.linkLost, "link.dropped", reason))
        guard handshakeComplete else { return }
        disconnect()
        eventHandler?(.disconnected(reason: reason))
    }

    private func failPending(_ error: Error) {
        greetingOperation = nil
        tcpGreetingTimeout?.cancel()
        tcpGreetingTimeout = nil
        let greeting = tcpGreetingWaiter
        tcpGreetingWaiter = nil
        greeting?.resume(throwing: error)
        let entries = pending
        pending.removeAll()
        for entry in entries.values {
            entry.timeout.cancel()
            entry.writer?.cancel()
            bluetooth.cancelWrite(entry.operation)
            entry.continuation.resume(throwing: error)
        }
    }

    // MARK: - Media

    /// Every file URI on the camera, newest first, with metadata where the camera gives it.
    public func listFiles() async throws -> [LunaMediaFile] {
        guard isControlReady else {
            throw CameraBackendError.unavailable("Connect the camera to browse clips.")
        }
        _ = try? await send(LunaProtocol.setAccessCameraFileState(LunaProtocol.albumAccessState))
        let listing = try LunaProtocol.fileList(
            response: await send(LunaProtocol.fileListRequest()))
        var files = listing.uris.map { LunaMediaFile(uri: $0) }
        if let body = try? await send(LunaProtocol.fileInfoListRequest()),
            let infos = try? LunaProtocol.fileInfoList(response: body)
        {
            let byURI = Dictionary(infos.map { ($0.uri, $0) }, uniquingKeysWith: { a, _ in a })
            files = files.map { byURI[$0.uri] ?? $0 }
        }
        return files.filter { !$0.isProxy }
    }

    /// Camera-rendered thumbnail (NV12 inside cmd 11 type 2).
    public func thumbnail(uri: String) async throws -> LunaThumbnail {
        try LunaThumbnail(
            response: await send(
                LunaProtocol.fileExtraRequest(uri, extraType: .thumbnail), timeout: .seconds(10)))
    }

    public func deleteFile(uri: String) async throws {
        _ = try await send(LunaProtocol.deleteFiles(uri))
    }
}

extension LunaCameraBackend: LunaMediaSourcePort, LunaMediaCatalogRecordSource {
    var mediaSourceState: LunaMediaSourceState? {
        guard isControlReady, let session, session.current.connection == .ready,
            session.current.authority == .owner
        else { return nil }
        return .init(
            session: session.id, epoch: session.current.epoch, connection: generation, host: cameraHost)
    }

    public func mediaService(for id: CameraSessionID) -> (any CameraMediaService)? {
        guard session?.id == id else { return nil }
        if let connectedMedia, connectedMedia.sessionID == id { return connectedMedia }
        let media = LunaMediaService(session: id, port: self)
        connectedMedia = media
        return media
    }

    public func mediaCatalogRecord(_ asset: MediaAssetID, binding: MediaBrowseBinding)
        -> LunaMediaCatalogRecord?
    {
        connectedMedia?.catalogRecord(asset, binding: binding)
    }

    func mediaRequest(_ request: LunaRequest, source: LunaMediaSourceState) async throws -> Data {
        guard mediaSourceState == source, let session else { throw MediaServiceError.retired }
        let reply = try await session.mediaRequest(request, epoch: source.epoch)
        guard mediaSourceState == source else { throw MediaServiceError.retired }
        return reply
    }

    func prepareMediaReturn(_ binding: MediaBrowseBinding) async {
        await prepareMediaLiveReturn?(binding)
    }
}
