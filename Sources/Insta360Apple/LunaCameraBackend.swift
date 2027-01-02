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
    public var onDeviceInformation: ((LunaDeviceInformation) -> Void)?
    /// Every request/notification summary, for the shell's diagnostics journal.
    public var onLog: ((String) -> Void)?
    /// Local Network evidence from the current connect only: a completed control handshake, or
    /// the camera link's explicit policy denial. Ordinary waiting is never reported.
    public var onLocalNetworkEvidence: ((CameraNetworkPermissionEvidence) -> Void)?
    /// Media packets seen per UCD2 subtype, with the first bytes of the latest (lab).
    public var mediaSubtypeStats: [UInt8: (count: Int, last: Data)] = [:]

    public var isOnCameraNetwork: Bool { LunaWiFi.localAddress != nil }
    public var isControlReady: Bool { current?.live == true }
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
    private let existingNetwork: Bool
    private var selected: MonitorCamera?
    private let connections = LunaConnectionSupervisor()
    private var current: LunaConnectionAttempt? { connections.current }
    /// The app's one retained hotspot owner for this backend; nil keeps the direct native calls.
    private let hotspot: CameraHotspotHost?
    private var connectedMedia: LunaMediaService?
    let mediaIO: (any LunaMediaIO)?
    /// App-owned native preparation, fenced by the captured session/epoch at composition.
    public var prepareMediaLiveReturn: (@MainActor (MediaBrowseBinding) async -> Void)?
    var clock: HostClock = .live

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
    }

    /// The only replacement path, shared by ordinary dials, recovery, commissioning
    /// and access-point return. Discovery and remembered routes stay with the backend.
    private func begin(cameraID: UUID, route: LunaRoute? = nil, savedSerial: String? = nil) -> LunaConnectionAttempt {
        let attempt = LunaConnectionAttempt(
            cameraID: cameraID, route: route, expectedSerial: savedSerial, clock: clock)
        replaceConnection(with: attempt)
        attempt.commandOwner = { [weak self] in self?.session?.commandOwner }
        attempt.onLog = { [weak self] in self?.onLog?($0) }
        attempt.onMedia = { [weak self, weak attempt] media in
            guard let self, let attempt, self.current === attempt else { return }
            self.handleMedia(media, attempt: attempt)
        }
        attempt.onNotification = { [weak self, weak attempt] message in
            guard let self, let attempt, self.current === attempt else { return }
            self.handleNotification(message, attempt: attempt)
        }
        attempt.onDisconnect = { [weak self, weak attempt] reason in
            guard let self, let attempt, self.current === attempt else { return }
            self.disconnect()
            guard self.current == nil else { return }
            self.eventHandler?(.disconnected(reason: reason))
        }
        return attempt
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
        let stored = store.credentials(cameraID: camera.id)
        let attempt = begin(
            cameraID: camera.id, route: route, savedSerial: camera.savedSerial ?? stored?.verifiedSerial)
        try attempt.validate()
        cameraHost = LunaProtocol.defaultHost
        lastRoute = (attempt.cameraID, route)
        selected = camera
        credentials = nil
        deviceInformation = nil
        do {
            try await attempt.perform { [self] in
                let identity = try store.identity()
                if let saved = stored?.verifiedSerial, let serial = camera.savedSerial, saved != serial {
                    throw ConnectionFailure.lunaSerialMismatch
                }
                try await establish(
                    camera: camera, identity: identity, lanOnly: lanOnly,
                    stored: stored, attempt: attempt)
            }
        } catch {
            if current === attempt, (error as? ConnectionFailure)?.reason == .permission(.localNetwork) {
                onLocalNetworkEvidence?(.policyDenied)
            }
            if current === attempt { disconnect() }
            throw error
        }
    }

    private func establish(
        camera: MonitorCamera, identity: UUID, lanOnly: LunaStationHost?,
        stored: LunaStoredWiFi?, attempt: LunaConnectionAttempt
    ) async throws {
        guard let route = attempt.route else { throw ConnectionFailure.lunaLinkClosed }
        var expectedSerial = attempt.expectedSerial
        switch route {
        case .cameraWiFi(let restoreAccessPoint):
            if !existingNetwork {
                // Bluetooth first whenever the camera advertises: it is quick once
                // approved, and it wakes the camera Wi-Fi, which Luna turns off when idle.
                // Saved Wi-Fi is the fallback for a camera that is not advertising. A camera
                // a setup may have moved is asked back over Bluetooth.
                if !restoreAccessPoint, !bluetooth.hasSeen(camera.id), let stored,
                    let serial = stored.verifiedSerial, expectedSerial == nil || expectedSerial == serial,
                    await quickJoin(stored, attempt: attempt)
                {
                    try attempt.validate()
                    expectedSerial = serial
                    credentials = stored
                } else {
                    try attempt.validate()
                    expectedSerial = try await bootstrapOverBluetooth(
                        camera: camera, identity: identity, attempt: attempt,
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
                try await openAtStationHost(lanOnly, on: network, identity: identity, attempt: attempt)
            } else {
                // LAN first: a camera last reached on this network is opened at its address
                // there, without Bluetooth; only when it does not answer as this camera is it
                // moved again.
                let known = stationHosts[camera.id].flatMap { host in
                    expectedSerial == nil || host.serial == expectedSerial ? host : nil
                }
                _ = try await LunaStationReconnect.run(
                    known: known, network: network, inUse: stationHostsHeld,
                    log: { [weak self] in self?.onLog?($0) },
                    direct: { known in
                        try await self.openAtStationHost(known, on: network, identity: identity, attempt: attempt)
                    },
                    move: {
                        try attempt.validate()
                        // The direct try's reachable time is no grace for the move's own link.
                        attempt.reachableAt = nil
                        try await self.moveAndFind(
                            camera: camera, identity: identity, network: network, attempt: attempt,
                            preferred: known.flatMap { $0.isOn(network) ? $0.host : nil })
                    })
            }
            try attempt.validate()
            await attempt.startStationKeepAlive(network, firmware: deviceInformation?.firmware) { [weak self] warning in
                self?.onLog?("luna: \(warning)")
                self?.eventHandler?(.note(warning))
            }
            try attempt.validate()
            if let serial = deviceInformation?.serial, !serial.isEmpty {
                stationHosts[camera.id] = LunaStationHost(
                    network: network.ssid, hotspot: network.hotspot, host: cameraHost, serial: serial)
            }
        }
        try attempt.validate()
        if case .cameraWiFi = route {
            emit(.openingVideo)
            try await openControl(
                attempt: attempt, identity: identity, expectedSerial: expectedSerial,
                localAddress: LunaWiFi.localAddress)
        }
        try attempt.validate()
        await refreshStatus()
        try await attempt.startLive()
        onLocalNetworkEvidence?(.operationSucceeded)
        try attempt.validate()
        if case .cameraWiFi = route { stationHosts[camera.id] = nil }
        startStatusPoll(attempt: attempt)
        emit(.streaming)
    }

    /// Joins saved Wi-Fi. Only openControl can prove which camera answered.
    private func quickJoin(_ stored: LunaStoredWiFi, attempt: LunaConnectionAttempt) async -> Bool {
        emit(.joiningWiFi)
        do {
            try await joinRetrying(stored, attempt: attempt, budget: .seconds(20))
            try attempt.validate()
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
        _ wifi: LunaStoredWiFi, attempt: LunaConnectionAttempt, budget: Duration = .seconds(60)
    ) async throws {
        guard let hotspot else {
            try await joinRetrying(wifi, attempt: attempt, budget: budget, operations: nil)
            return
        }
        // One scope for the whole loop: a replacement connect retires this loop's queued
        // removals, and no retry reaches the OS while an earlier apply is still pending.
        try await hotspot.withAttempt({ attempt.active }) { [weak self] operations in
            guard let self else { throw CancellationError() }
            try await self.joinRetrying(wifi, attempt: attempt, budget: budget, operations: operations)
        }
    }

    private func joinRetrying(
        _ wifi: LunaStoredWiFi, attempt: LunaConnectionAttempt, budget: Duration, operations: CameraHotspotOperations?
    ) async throws {
        let prefix = configuration.logPrefix
        let appName = configuration.appName
        try await LunaJoinAttempts.run(
            budget: budget, clock: attempt.clock,
            onCameraNetwork: { [weak self] in
                // Already on the camera subnet (auto-join, the operator joined in Settings, or
                // the operator answered the system Join alert late).
                guard LunaWiFi.localAddress != nil else { return false }
                let currentSSID = await LunaStationPath.currentSSID()
                guard currentSSID == nil || currentSSID == wifi.ssid else { return false }
                self?.noteReachable(attempt)
                return true
            },
            validate: { try attempt.validate() },
            attemptStarts: { [weak self] number in
                guard attempt.active, number == 3 else { return }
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
                    reachable: { [weak self] in self?.noteReachable(attempt) })
            })
    }

    private func bootstrapOverBluetooth(
        camera: MonitorCamera, identity: UUID, attempt: LunaConnectionAttempt, restoreAccessPoint: Bool = false
    ) async throws -> String {
        let (serial, reply) = try await authorizeOverBluetooth(
            camera: camera, identity: identity, attempt: attempt)
        let saved = try saveCameraWiFi(reply, serial: serial, cameraID: camera.id)
        if restoreAccessPoint {
            // A setup may have left the camera on another network: its own access point first.
            onLog?("luna: asking the camera back onto its own Wi-Fi")
            _ = try await attempt.request(
                LunaProtocol.wifiModeRequest(
                    .accessPoint, countryCode: try? LunaProtocol.wifiCountryCode(response: reply)))
        }
        try attempt.validate()
        attempt.closeBluetooth()
        emit(.joiningWiFi)
        try await joinRetrying(saved, attempt: attempt, budget: .seconds(120))
        try attempt.validate()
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
        camera: MonitorCamera, identity: UUID, network: LunaStationNetwork, attempt: LunaConnectionAttempt
    ) async throws -> (serial: String, address: String?) {
        try LunaStationJoin.check(network)
        let (serial, reply) = try await authorizeOverBluetooth(
            camera: camera, identity: identity, attempt: attempt)
        _ = try saveCameraWiFi(reply, serial: serial, cameraID: camera.id)
        let address = try await moveAuthorized(onto: network, credentials: reply, attempt: attempt)
        return (serial, address)
    }

    /// The move itself, on the authorized Bluetooth session: SET_WIFI_MODE station, the phone's
    /// details, the join (`LunaStationJoin`) and the camera's remembered network; Bluetooth then
    /// closes. `credentials` is the credential read's reply (the camera's region). Returns any
    /// address the camera reported.
    private func moveAuthorized(onto network: LunaStationNetwork, credentials reply: Data, attempt: LunaConnectionAttempt)
        async throws -> String?
    {
        emit(.joiningWiFi)
        eventHandler?(.note("Moving the camera to “\(network.ssid)”…"))
        let country = try? LunaProtocol.wifiCountryCode(response: reply)
        _ = try await attempt.request(LunaProtocol.wifiModeRequest(.station, countryCode: country))
        try attempt.validate()
        _ = try? await attempt.request(
            LunaProtocol.phoneInfoRequest(
                .ios, manufacturer: "Apple", model: Self.deviceModel, osVersion: Self.osVersion))
        try attempt.validate()
        let join = LunaStationJoin(
            send: { request in _ = try await attempt.request(request) },
            events: attempt.stationEvents, clock: clock,
            checkCurrent: { try attempt.validate() })
        let result: LunaStationJoinResult
        do {
            result = try await join.run(network)
        } catch let failure as ConnectionFailure {
            onLog?("luna: station join failed \(failure.code)")
            throw failure
        }
        try attempt.validate()
        attempt.stationJoinedAt = clock.now()
        onLog?("luna: station join \(result)")
        _ = try? await attempt.request(
            LunaProtocol.stationRememberRequest(ssid: network.ssid, password: network.password))
        try attempt.validate()
        attempt.closeBluetooth()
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
        let stored = store.credentials(cameraID: camera.id)?.verifiedSerial
        let attempt = begin(cameraID: camera.id, savedSerial: camera.savedSerial ?? stored)
        try attempt.validate()
        selected = camera
        do {
            return try await attempt.perform { [self] in
                if let stored, let serial = camera.savedSerial, stored != serial {
                    throw ConnectionFailure.lunaSerialMismatch
                }
                let (serial, reply) = try await authorizeOverBluetooth(
                    camera: camera, identity: store.identity(), attempt: attempt)
                _ = try saveCameraWiFi(reply, serial: serial, cameraID: camera.id)
                try attempt.validate()
                attempt.stationAuthorization = reply
                return serial
            }
        } catch {
            if current === attempt { disconnect() }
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
        guard let attempt = current, let credentials = attempt.stationAuthorization else {
            throw ConnectionFailure.luna(
                .other, "station.not-authorized",
                "The camera is not connected over Bluetooth. Add it again.", phase: .link)
        }
        attempt.stationAuthorization = nil
        defer { connections.finish(attempt) }
        do {
            try LunaStationJoin.check(network)
            return try await attempt.perform { [self] in
                try await moveAuthorized(onto: network, credentials: credentials, attempt: attempt)
            }
        } catch {
            if current === attempt { disconnect() }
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
        _ known: LunaStationHost, on network: LunaStationNetwork, identity: UUID, attempt: LunaConnectionAttempt
    ) async throws {
        try await LunaStationOpen.run(
            known, on: network, inUse: stationHostsHeld,
            join: {
                emit(.joiningWiFi)
                eventHandler?(.note("Reconnecting to the camera on “\(network.ssid)”…"))
                let local = try await joinStation(network, attempt: attempt)
                try attempt.validate()
                // A Mac on several networks dials the known host from the one that holds it.
                return LunaStationPath.address(hotspot: network.hotspot, toward: known.host)?.address ?? local.address
            },
            probe: { host, local in await LunaStationPath.probe(host, local: local) },
            open: { host, serial, local in
                try attempt.validate()
                cameraHost = host
                noteReachable(attempt)
                emit(.openingVideo)
                do {
                    try await openControl(
                        attempt: attempt, identity: identity, expectedSerial: serial, localAddress: local)
                } catch {
                    try attempt.validate()
                    if (error as? ConnectionFailure)?.reason == .wrongCamera {
                        onLog?("luna: another camera answered at the known address")
                    }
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
        camera: MonitorCamera, identity: UUID, network: LunaStationNetwork, attempt: LunaConnectionAttempt, preferred: String?
    ) async throws {
        let moved = try await moveOverBluetooth(
            camera: camera, identity: identity, network: network, attempt: attempt)
        try attempt.validate()
        emit(.openingVideo)
        let local = try await joinStation(network, attempt: attempt)
        try attempt.validate()
        eventHandler?(.note("Finding the camera on “\(network.ssid)”…"))
        // Several cameras may share the network: a host whose serial is not this camera's is
        // closed and skipped, and the search goes on.
        // A Mac on Wi-Fi and Ethernet searches both, the joined network first.
        let networks = [local] + LunaStationPath.stationAddresses(hotspot: network.hotspot).filter { $0 != local }
        var budget = Duration.seconds(60)
        if let stationJoinedAt = attempt.stationJoinedAt, LunaStationKeepAlive.needsRenewal(deviceInformation?.firmware),
            network.password.isEmpty
        {
            budget = max(.zero, LunaStationKeepAlive.lifetime - (clock.now() - stationJoinedAt)
                - LunaStationKeepAlive.responseBudget)
        }
        guard
            try await LunaStationPath.findRequestedCamera(
                on: networks, preferred: moved.address ?? preferred, budget: budget,
                excluding: stationHostsHeld,
                isCurrent: { attempt.active },
                open: { host, localAddress in
                    try attempt.validate()
                    cameraHost = host
                    noteReachable(attempt)
                    emit(.openingVideo)
                    do {
                        try await openControl(
                            attempt: attempt, identity: identity, expectedSerial: moved.serial,
                            localAddress: localAddress)
                    } catch let failure as ConnectionFailure where failure.reason == .wrongCamera {
                        try attempt.validate()
                        onLog?("luna: another camera answered on the setup's network; searching on")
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
    private func joinStation(_ network: LunaStationNetwork, attempt: LunaConnectionAttempt) async throws
        -> LunaStationPath.Address
    {
        let prefix = configuration.logPrefix
        guard let hotspot, !network.hotspot else {
            return try await LunaStationPath.joinPhone(to: network, logPrefix: prefix, apply: nil)
        }
        var joined: LunaStationPath.Address?
        try await hotspot.withAttempt({ attempt.active }) { operations in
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
    private func authorizeOverBluetooth(camera: MonitorCamera, identity: UUID, attempt: LunaConnectionAttempt)
        async throws -> (serial: String, credentials: Data)
    {
        try attempt.validate()
        try await reachOverBluetooth(name: camera.name, attempt: attempt)
        let result = try await authorizeLink(identity: identity, attempt: attempt)
        try attempt.validate()
        return result
    }

    /// The camera's Bluetooth link, up once its first notification arrived (or after 5 s).
    /// `reports` false keeps the connect phases out of it (a return to the access point).
    private func reachOverBluetooth(name: String, attempt: LunaConnectionAttempt, reports: Bool = true)
        async throws
    {
        if reports { emit(.connecting) }
        onLog?("luna: BLE connect \(name)")
        try await attempt.reachBluetooth(bluetooth)
    }

    /// On the Bluetooth link: the camera's identity, the encrypted session, this phone's approval
    /// and the encrypted credential read. `reports` false keeps the connect phases and the camera
    /// information out of it (a return to the access point is no connection).
    private func authorizeLink(identity: UUID, attempt: LunaConnectionAttempt, reports: Bool = true)
        async throws -> (serial: String, credentials: Data)
    {
        let result = try await bluetoothAuthorization(attempt: attempt, reports: reports).run(identity: identity)
        try attempt.validate()
        return result
    }

    /// The authorization over this backend's Bluetooth link (`authorizeLink`).
    private func bluetoothAuthorization(attempt: LunaConnectionAttempt, reports: Bool) -> LunaBluetoothAuthorization {
        LunaBluetoothAuthorization(
            send: { request in
                let reply = try await attempt.request(request)
                try attempt.validate()
                return reply
            },
            agreed: { key in attempt.agreed(key) },
            awaitApproval: { identity in try await attempt.waitForApproval(identity: identity) },
            appName: configuration.appName, expectedSerial: attempt.expectedSerial,
            phase: { [weak self] phase in if reports, attempt.active { self?.emit(phase) } },
            identified: { [weak self] info in
                guard reports, let self, attempt.active else { return }
                self.deviceInformation = info
                self.onDeviceInformation?(info)
                self.eventHandler?(.information(CameraInformation(model: info.model, firmware: info.firmware)))
            })
    }

    /// Records when this connect first held its camera network address: the Local Network
    /// denial deadline counts from here, not from the later control link start.
    private func noteReachable(_ attempt: LunaConnectionAttempt) {
        guard attempt.active, attempt.reachableAt == nil else { return }
        attempt.reachableAt = .now
        onLog?("luna: camera network reachable")
    }

    private func openControl(
        attempt: LunaConnectionAttempt, identity: UUID, expectedSerial: String?, localAddress: String?
    ) async throws {
        let info: LunaDeviceInformation
        do {
            info = try await attempt.openControl(
                host: cameraHost, localAddress: localAddress, identity: identity, serial: expectedSerial)
        } catch let failure as ConnectionFailure where failure.reason == .notApproved {
            try attempt.validate()
            // Drop the saved shortcut so the next connection asks over Bluetooth.
            store.forget(cameraID: attempt.cameraID)
            throw failure
        }
        try attempt.validate()
        deviceInformation = info
        onDeviceInformation?(info)
        try attempt.validate()
        eventHandler?(.information(CameraInformation(model: info.model, firmware: info.firmware)))
    }

    #if DEBUG
        /// The SIMULATED review camera follows the same lifetime as a live connection.
        public func connect(review camera: LunaReviewCamera) {
            let attempt = begin(cameraID: Self.existingNetworkCameraID)
            if attempt.active { attempt.connect(review: camera) }
        }
    #endif

    public func disconnect() {
        replaceConnection(with: nil)
    }

    private func replaceConnection(with next: LunaConnectionAttempt?) {
        connections.replace(with: next)
        bluetooth.stopScan()
        session?.retireCommandSource()
        connectedMedia?.retire()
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
        let attempt = begin(cameraID: cameraID, savedSerial: store.credentials(cameraID: cameraID)?.verifiedSerial)
        defer { connections.finish(attempt) }
        guard let identity = try? store.identity() else {
            return .failed(LunaAccessPointReturn.notAuthorized)
        }
        let restore = LunaAccessPointRestore(
            link: { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.reachOverBluetooth(
                    name: cameraID.uuidString, attempt: attempt, reports: false)
            },
            authorization: bluetoothAuthorization(attempt: attempt, reports: false), identity: identity,
            close: { attempt.closeBluetooth() })
        let result = try await attempt.perform { try await restore.run() }
        onLog?("luna: return to access point \(result.failure?.code ?? "done")")
        guard current === attempt else { throw CancellationError() }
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
        let retired = connections.revision
        LunaWiFi.leave(ssid: ssid) { [weak self] ssid in
            hotspot.remove(ssid) { self?.connections.revision == retired && isCurrent() }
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
        try await current?.restartLive()
    }

    /// Stop live video while the socket stays open (media browsing over HTTP).
    public func pauseLive() async {
        guard isControlReady else { return }
        _ = try? await send(LunaProtocol.stopLiveRequest)
    }

    public var secondsSinceVideo: TimeInterval? {
        guard let attempt = current, let last = attempt.lastVideoAt else { return nil }
        let elapsed = (attempt.clock.now() - last).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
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
        guard let attempt = current, attempt.authorized else { return }
        if let body = try? await attempt.request(LunaProtocol.statusRequest()), attempt.authorized,
            let status = try? LunaDeviceStatus(response: body)
        {
            deliver(status)
        }
        guard attempt.authorized else { return }
        await refreshShootingMode()
        guard attempt.authorized else { return }
        await refreshSettings()
        guard attempt.authorized else { return }
        await refreshRemainingTime()
        guard attempt.authorized else { return }
        await refreshCapture()
    }

    /// Device options 40/41: which shooting mode (and so which settings bank) is active.
    public func refreshShootingMode() async {
        guard let attempt = current, attempt.authorized else { return }
        guard let body = try? await attempt.request(LunaProtocol.shootingModeRequest()),
            attempt.authorized, let status = try? LunaDeviceStatus(response: body)
        else { return }
        deliver(status)
    }

    public func refreshSettings() async {
        guard let attempt = current, attempt.authorized else { return }
        if let body = try? await attempt.request(
            LunaProtocol.getPhotographyOptions(Self.settingTypes, mode: functionMode)),
            attempt.authorized, let settings = try? LunaPhotographySettings(response: body)
        {
            deliver(settings)
        }
    }

    /// Photography option 99 for the active mode: remaining record time per card, as the
    /// official app polls it. The reply carries only option 99, so other settings stay.
    func refreshRemainingTime() async {
        guard let attempt = current, attempt.authorized else { return }
        guard
            let body = try? await attempt.request(LunaProtocol.remainingTimeRequest(functionMode: functionMode)),
            attempt.authorized, let settings = try? LunaPhotographySettings(response: body)
        else { return }
        deliver(settings)
    }

    /// Capture state (cmd 15): recording and the record timer.
    public func refreshCapture() async {
        guard let attempt = current, attempt.authorized else { return }
        guard let body = try? await attempt.request(LunaProtocol.captureStatusRequest),
            attempt.authorized, let capture = try? LunaCaptureStatus(captureStatusResponse: body)
        else { return }
        deliver(capture)
    }

    /// Every photography type the monitor shows.
    public static let settingTypes: [UInt32] = [
        6, 7, 18, 20, 21, 24, 31, 33, 35, 39, 40, 43, 46, 53, 72, 73, 91, 92, 93, 100, 104,
    ]

    private func startStatusPoll(attempt: LunaConnectionAttempt) {
        attempt.statusPoll?.cancel()
        attempt.statusPoll = Task { [weak self, weak attempt, clock] in
            var tick = 0
            while !Task.isCancelled {
                do { try await clock.sleep(.seconds(1)) } catch { return }
                guard let self, let attempt, attempt.live else { return }
                tick += 1
                // Capture state every second (record timer); battery/storage every 5 s.
                await self.refreshCapture()
                guard !Task.isCancelled, attempt.live else { return }
                if tick % 5 == 0,
                    let body = try? await attempt.request(LunaProtocol.statusRequest()),
                    let status = try? LunaDeviceStatus(response: body)
                {
                    guard attempt.live else { return }
                    self.deliver(status)
                }
                guard !Task.isCancelled, attempt.live else { return }
                if tick % 5 == 0 { await self.refreshRemainingTime() }
            }
        }
    }

    // MARK: - Requests

    /// Send one request and return the camera's 200 body. Throws on 500 or timeout.
    @discardableResult
    public func send(_ request: LunaRequest, timeout: Duration = .seconds(8)) async throws -> Data {
        guard let attempt = current, attempt.live else { throw ConnectionFailure.lunaLinkClosed }
        return try await attempt.request(request, timeout: timeout)
    }

    private func sendAdmitted(
        _ build: @escaping LunaCommandRequestBuilder,
        admission: LunaCommandAdmission, timeout: Duration = .seconds(8),
        didDispatch: @escaping LunaCommandDidDispatch
    ) async throws -> Data {
        guard let attempt = current, attempt.live else { throw LunaCommandAdmissionError.expired }
        try admission.require(owner: session?.commandOwner)
        let request = try build()
        return try await attempt.request(
            request, timeout: timeout, admission: admission, build: build, didDispatch: didDispatch)
    }

    private func handleMedia(_ media: LunaMediaPacket, attempt: LunaConnectionAttempt) {
        mediaSubtypeStats[media.subtype, default: (0, Data())].count += 1
        mediaSubtypeStats[media.subtype]?.last = media.bytes.prefix(64)
        if let video = media.hevcAnnexB {
            attempt.lastVideoAt = attempt.clock.now()
            eventHandler?(
                .videoAccessUnit(video, timestampMilliseconds: media.timestamp))
        } else if let imu = media.imuSamples, !imu.isEmpty {
            onIMU?(imu)
        } else if let track = media.trackFrame, track != attempt.lastTrackFrame {
            if track.rawState != attempt.lastTrackFrame?.rawState {
                onLog?("luna: track state \(track.rawState)")
            }
            attempt.lastTrackFrame = track
            onTrackFrame?(track)
        }
    }

    private func handleNotification(_ message: UCD2Message, attempt: LunaConnectionAttempt) {
        guard let note = try? LunaNotification(message: message) else { return }
        switch note {
        case .captureStatus(let capture):
            deliver(capture)
        case .photographyChanged(let settings):
            deliver(settings)
        case .subMode, .storage, .battery, .batteryLow:
            // The notice carries a partial view; re-read the whole status.
            Task { [weak self] in
                guard let self, attempt.authorized,
                    let body = try? await attempt.request(LunaProtocol.statusRequest()), attempt.authorized,
                    let status = try? LunaDeviceStatus(response: body)
                else { return }
                self.deliver(status)
                guard attempt.authorized else { return }
                await self.refreshShootingMode()
                guard attempt.authorized else { return }
                await self.refreshSettings()
            }
        default:
            break
        }
        onNotification?(note)
    }

    // MARK: - Media

    /// Every file URI on the camera, newest first, with metadata where the camera gives it.
    public func listFiles() async throws -> [LunaMediaFile] {
        guard let attempt = current, attempt.live else {
            throw CameraBackendError.unavailable("Connect the camera to browse clips.")
        }
        _ = try? await attempt.request(LunaProtocol.setAccessCameraFileState(LunaProtocol.albumAccessState))
        let listing = try LunaProtocol.fileList(
            response: await attempt.request(LunaProtocol.fileListRequest()))
        var files = listing.uris.map { LunaMediaFile(uri: $0) }
        if let body = try? await attempt.request(LunaProtocol.fileInfoListRequest()),
            let infos = try? LunaProtocol.fileInfoList(response: body)
        {
            let byURI = Dictionary(infos.map { ($0.uri, $0) }, uniquingKeysWith: { a, _ in a })
            files = files.map { byURI[$0.uri] ?? $0 }
        }
        try attempt.validate()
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
            session: session.id, epoch: session.current.epoch, connection: connections.revision, host: cameraHost)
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
