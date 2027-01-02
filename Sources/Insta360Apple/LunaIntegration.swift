import Foundation
import Insta360Protocol
import OpenCineCore
import OpenCineMedia

extension ConnectionFailure {
    /// A Luna connection failure. The message is the copy the backend has always shown; the code
    /// is `<integration>.<code>` for diagnostics.
    static func luna(
        _ reason: Reason, _ code: String, _ message: String, phase: ConnectionPhase? = nil,
        actions: [RecoveryAction] = [.retry]
    ) -> ConnectionFailure {
        ConnectionFailure(
            reason: reason, phase: phase, title: "Couldn’t connect over Camera Wi-Fi", message: message,
            actions: actions, code: "\(LunaCameraSession.integration.rawValue).\(code)")
    }

    static let lunaSerialMismatch = luna(
        .wrongCamera, "wifi.serial-mismatch",
        "The Wi-Fi connection reached a different camera. Join the selected camera's network and retry.",
        phase: .negotiating)
    static let lunaHeldElsewhere = luna(
        .heldElsewhere, "approval.held-elsewhere",
        "The camera is connected to another phone. Close the Insta360 app on the other device, then connect again.",
        phase: .awaitingApproval)
    static let lunaLinkClosed = luna(.linkLost, "link.closed", "The camera connection is not open.")
    static let lunaBluetoothClosed = luna(
        .linkLost, "bluetooth.closed", "The camera Bluetooth connection closed.", phase: .link)
}

/// A Wi-Fi or hotspot setup the camera joins (station mode). Never shows the password.
public struct LunaStationNetwork: Equatable, Sendable, CustomStringConvertible,
    CustomDebugStringConvertible
{
    public var ssid: String
    public var password: String
    /// This phone's Personal Hotspot rather than a router's Wi-Fi.
    public var hotspot: Bool

    public init(ssid: String, password: String, hotspot: Bool) {
        self.ssid = ssid
        self.password = password
        self.hotspot = hotspot
    }

    public var description: String {
        "LunaStationNetwork(\(ssid), hotspot: \(hotspot), password: <redacted>)"
    }
    public var debugDescription: String { description }
}

/// How a connect reaches the camera.
public enum LunaRoute: Equatable, Sendable {
    /// This phone joins the camera's own Wi-Fi. `restoreAccessPoint`: a setup may have moved the
    /// camera onto another network, so it is asked back onto its own first.
    case cameraWiFi(restoreAccessPoint: Bool)
    /// The camera joins this network over Bluetooth and is found there.
    case station(LunaStationNetwork)
}

/// What `LunaIntegration` needs from the Luna backend: discovery, one connection, its session,
/// and forgetting a camera's saved Wi-Fi. `LunaCameraBackend` is the one implementation; tests
/// script a fake.
@MainActor
public protocol LunaConnectPort: AnyObject {
    var eventHandler: ((CameraBackendEvent) -> Void)? { get set }
    /// The serial the last connection verified; `nil` when none was read.
    var connectedSerial: String? { get }
    /// The body the last connection identified; `nil` when none was read.
    var connectedModel: LunaModel? { get }
    /// The camera network the last connection joined.
    var joinedNetwork: String? { get }
    func startScan() async throws
    func stopScan()
    /// Whether this run has heard the camera advertise, so Bluetooth can reach it now.
    func hasSeen(_ cameraID: UUID) -> Bool
    /// Whether saved camera Wi-Fi exists for a camera that is not advertising.
    func hasSavedWiFi(cameraID: UUID) -> Bool
    /// Bluetooth bootstrap or saved Wi-Fi, then the control link. Throws `ConnectionFailure`.
    func connect(to camera: MonitorCamera) async throws
    func disconnect()
    /// A new core session for the next connection; the previous one closes as replaced.
    func openSession() -> LunaCameraSession
    /// Optional source service for this exact session, registered by the connected camera.
    func mediaService(for session: CameraSessionID) -> (any CameraMediaService)?
    /// Drops the camera's saved Wi-Fi. The approval identity stays.
    func forget(cameraID: UUID)
    /// The connect over `route`: camera Wi-Fi as `connect(to:)`, or moving the camera onto a
    /// Wi-Fi or hotspot setup and finding it there. Throws `ConnectionFailure`.
    func connect(to camera: MonitorCamera, route: LunaRoute) async throws
    /// The password this phone keeps for a Wi-Fi or hotspot setup.
    func stationPassword(for network: String, hotspot: Bool) -> String?
    /// Keeps a Wi-Fi or hotspot setup's password on this phone.
    func saveStation(_ network: LunaStationNetwork)
    /// One try at asking the camera back onto its own Wi-Fi over Bluetooth (authorize, access
    /// point mode, disconnect). Ends this port's connection first; never a record command.
    /// Throws only `CancellationError`.
    func returnToAccessPoint(cameraID: UUID) async throws -> LunaAccessPointReturn
}

extension LunaConnectPort {
    public func mediaService(for session: CameraSessionID) -> (any CameraMediaService)? { nil }

    /// A port without station mode connects over camera Wi-Fi only.
    public func connect(to camera: MonitorCamera, route: LunaRoute) async throws {
        guard case .cameraWiFi = route else {
            throw ConnectionFailure.luna(
                .unsupported, "route.unsupported", "This camera connects over its own Wi-Fi only.")
        }
        try await connect(to: camera)
    }
    public func stationPassword(for network: String, hotspot: Bool) -> String? { nil }
    public func saveStation(_ network: LunaStationNetwork) {}
    /// A port without Bluetooth cannot move a camera, so it has nothing to return.
    public func returnToAccessPoint(cameraID: UUID) async throws -> LunaAccessPointReturn {
        .failed(LunaAccessPointReturn.unsupported)
    }
}

extension LunaConnectPort {
    /// A port that cannot identify the body leaves the saved model as the sighting named it.
    public var connectedModel: LunaModel? { nil }
}

extension LunaCameraBackend: LunaConnectPort {
    public var connectedSerial: String? { deviceInformation?.serial }
    public var joinedNetwork: String? { credentials?.ssid }
}

/// The Luna `CameraIntegration` (SHELL-02): passive Bluetooth discovery, one connection at a time
/// over the backend's Bluetooth bootstrap or saved Wi-Fi, approval and network-join prompts,
/// typed failures with the backend's copy, and forget. Every backend event is also forwarded to
/// `onEvent` (video, camera information, drops) for the app's live view.
@MainActor
public final class LunaIntegration: CameraIntegration {
    public nonisolated var id: IntegrationID { LunaCameraSession.integration }
    /// One profile per supported body (`LunaModel.supported`), titled with its name; a saved
    /// camera's model is that title once a connection identified it.
    public nonisolated let profiles = LunaModel.supported.map { model in
        CameraProfile(
            id: "\(LunaCameraSession.integration.rawValue).\(model.name.lowercased().replacingOccurrences(of: " ", with: "-"))",
            title: model.name,
            routes: [.cameraAccessPoint, .infrastructureNetwork, .phoneHotspot],
            addableRoutes: StationRoutes.moving)
    }
    public nonisolated let discoveryModes: Set<DiscoveryMode> = [.passive]
    public var onEvent: ((CameraBackendEvent) -> Void)?
    /// Why passive discovery is not running (Bluetooth off or not allowed); `nil` while it runs.
    /// Discovery stays subscribed: the app shows this in its pairing slot and calls
    /// `retryDiscovery()` (back from Settings, for example).
    public private(set) var discoveryFailure: ConnectionFailure? {
        didSet {
            if discoveryFailure != oldValue {
                onDiscoveryFailure?(discoveryFailure)
                publishDiscoveryRunning()
            }
        }
    }
    public var onDiscoveryFailure: ((ConnectionFailure?) -> Void)?
    /// Stores a record before an attempt that moves the camera: the setup being added and the
    /// move itself are remembered first, so a later camera Wi-Fi connect asks the camera back
    /// onto its own access point even when this attempt fails. The app upserts it. A record made
    /// from a sighting (no routes yet) is stored only once the camera starts to move, so an attempt
    /// that fails before then leaves no saved camera behind.
    public var saveRecord: (SavedCamera) -> Void = { _ in }

    /// The connect card's plan over camera Wi-Fi, in the order the backend runs it.
    public static let steps = StationRoutes.steps(nil)
    /// The plan for a route: camera Wi-Fi, or moving the camera to a Wi-Fi or hotspot setup.
    public static func steps(_ route: SavedRoute?) -> [ConnectionStep] { StationRoutes.steps(route) }
    /// How long a saved connection gives Bluetooth to hear the camera before saved Wi-Fi.
    static let sightingGrace: TimeInterval = 4
    static let sightingStep = Duration.milliseconds(100)
    static let approve = "Approve on the camera"
    static let reading = "Reading Wi-Fi credentials…"
    static let joining = "Joining camera Wi-Fi…"

    private let port: any LunaConnectPort
    private let now: () -> Date
    private let sleep: (Duration) async throws -> Void
    private var sightings: [NearbyCamera] = []
    private var listeners: [UUID: AsyncStream<[NearbyCamera]>.Continuation] = [:]
    /// Sighting graces holding the scan, so the last discovery listener leaving cannot stop it.
    private var graceScans = 0
    private var runningListeners: [UUID: AsyncStream<Bool>.Continuation] = [:]
    private var current: Attempt?

    @MainActor
    private final class Attempt {
        let target: ConnectTarget
        let camera: MonitorCamera
        /// The saved or added route this attempt uses; nil for a nearby camera.
        let route: SavedRoute?
        let lunaRoute: LunaRoute
        let continuation: AsyncStream<ConnectionEvent>.Continuation
        let id = ConnectionAttemptID()
        var task: Task<Void, Never>?
        var phase: ConnectionPhase = .link
        var step = 0
        var prompt: ConnectionPrompt?
        var note: String?
        /// A record made from a sighting, stored once the camera starts to move.
        var saveOnMove: SavedCamera?

        var steps: [ConnectionStep] { LunaIntegration.steps(route) }
        var moving: Bool { route.map { StationRoutes.moves($0.kind) } ?? false }

        init(
            target: ConnectTarget, camera: MonitorCamera, route: SavedRoute?, lunaRoute: LunaRoute,
            continuation: AsyncStream<ConnectionEvent>.Continuation
        ) {
            self.target = target
            self.camera = camera
            self.route = route
            self.lunaRoute = lunaRoute
            self.continuation = continuation
        }
    }

    public init(
        port: any LunaConnectPort, now: @escaping () -> Date = Date.init,
        sleep: @escaping (Duration) async throws -> Void = hostSleep(for:)
    ) {
        self.port = port
        self.now = now
        self.sleep = sleep
        port.eventHandler = { [weak self] event in self?.handle(event) }
    }

    // MARK: Discovery

    public func discover(_ mode: DiscoveryMode) -> AsyncStream<[NearbyCamera]> {
        guard discoveryModes.contains(mode) else { return AsyncStream { $0.finish() } }
        let key = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: [NearbyCamera].self, bufferingPolicy: .bufferingNewest(1))
        let first = listeners.isEmpty
        listeners[key] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.stopListening(key) }
        }
        continuation.yield(sightings)
        if first { startScanning() }
        return stream
    }

    /// Starts the scan again while discovery is subscribed and not running.
    public func retryDiscovery() {
        if !listeners.isEmpty, discoveryFailure != nil { startScanning() }
    }

    /// Whether passive discovery is running now (IA-336): a failed start leaves the pages without
    /// a scanning status until `retryDiscovery()` succeeds.
    public var discoveryRunning: AsyncStream<Bool> {
        AsyncStream<Bool> { continuation in
            let key = UUID()
            runningListeners[key] = continuation
            continuation.yield(discoveryFailure == nil)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.runningListeners[key] = nil }
            }
        }
    }

    private func publishDiscoveryRunning() {
        for continuation in runningListeners.values { continuation.yield(discoveryFailure == nil) }
    }

    private func startScanning() {
        Task { [weak self] in
            do {
                try await self?.port.startScan()
                self?.discoveryFailure = nil
            } catch {
                guard let self, !self.listeners.isEmpty else { return }
                self.discoveryFailure =
                    error as? ConnectionFailure ?? .luna(.other, "bluetooth.scan-failed", error.localizedDescription)
            }
        }
    }

    private func stopListening(_ key: UUID) {
        guard listeners.removeValue(forKey: key) != nil, listeners.isEmpty else { return }
        discoveryFailure = nil
        // A sighting grace still waiting for the advert keeps the scan (Kotlin twin: `listening`).
        if graceScans == 0 { port.stopScan() }
    }

    // MARK: Connecting

    public func connect(_ target: ConnectTarget) -> AsyncStream<ConnectionEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: ConnectionEvent.self)
        func fail(_ failure: ConnectionFailure) -> AsyncStream<ConnectionEvent> {
            continuation.yield(.failed(failure))
            continuation.finish()
            return stream
        }
        guard let camera = Self.monitorCamera(for: target) else {
            return fail(.luna(.unsupported, "route.unsupported", "This setup cannot be added."))
        }
        var route: SavedRoute?
        var lunaRoute = LunaRoute.cameraWiFi(restoreAccessPoint: false)
        var saveOnMove: SavedCamera?
        switch target {
        case .nearby: break
        case .saved(let saved, let routeID):
            route = saved.routes.first { $0.id == routeID }
            if let route, StationRoutes.moves(route.kind) {
                let hotspot = route.kind == .phoneHotspot
                guard let network = route.network,
                    let password = port.stationPassword(for: network, hotspot: hotspot)
                else {
                    return fail(
                        StationRoutes.withRouteActions(
                            .luna(
                                .other, "station.password-missing",
                                "This phone has no password for this setup. Edit the setup to enter it again.",
                                phase: .joiningNetwork),
                            route: route, camera: saved))
                }
                lunaRoute = .station(LunaStationNetwork(ssid: network, password: password, hotspot: hotspot))
                saveRecord(StationRoutes.stamping(saved, movingTo: route.kind))
            } else {
                lunaRoute = .cameraWiFi(restoreAccessPoint: StationRoutes.mayBeInStationRole(saved))
            }
        case .addRoute(let saved, let draft):
            guard let added = StationRoutes.route(adding: draft), let network = added.network else {
                return fail(.luna(.unsupported, "route.unsupported", "This setup cannot be added."))
            }
            let hotspot = added.kind == .phoneHotspot
            let password = draft.secret ?? port.stationPassword(for: network, hotspot: hotspot) ?? ""
            let station = LunaStationNetwork(ssid: network, password: password, hotspot: hotspot)
            route = added
            lunaRoute = .station(station)
            port.saveStation(station)
            let remembered = StationRoutes.stamping(StationRoutes.adding(added, to: saved), movingTo: added.kind)
            // Every record this integration saves has the camera's own Wi-Fi route, so one without
            // routes was made from a sighting: it is stored once the camera moves (`moved(_:)`).
            if saved.routes.isEmpty { saveOnMove = remembered } else { saveRecord(remembered) }
        }
        // One backend, one connection: a newer attempt ends the older one, whichever camera.
        current?.continuation.finish()
        let attempt = Attempt(
            target: target, camera: camera, route: route, lunaRoute: lunaRoute, continuation: continuation)
        attempt.saveOnMove = saveOnMove
        current = attempt
        continuation.onTermination = { [weak self] termination in
            guard case .cancelled = termination else { return }
            Task { @MainActor in self?.cancel(attempt) }
        }
        let session = port.openSession()
        report(attempt)
        attempt.task = Task { [weak self] in
            // Replaced before it started: never dial the older camera.
            if let self, self.current !== attempt { return }
            await self?.waitForSightingIfSaved(attempt)
            if let self, self.current !== attempt { return }
            do {
                try await self?.port.connect(to: camera, route: attempt.lunaRoute)
                self?.connected(attempt, session: session)
            } catch {
                self?.failed(attempt, error)
            }
        }
        return stream
    }

    /// The target that moves a camera seen over Bluetooth onto `network` and finds it there, as
    /// Multiview's add does (Kotlin twin, same name): an Add setup, so the setup's password is kept
    /// and the connected event carries the session and the record with the camera's own Wi-Fi and
    /// the setup, the setup preferred. A sighting that is already a saved camera (`savedID`) adds
    /// the setup to `saved`, its record, so its camera Wi-Fi, other setups and serial stay (a Wi-Fi
    /// setup takes the place of its earlier Wi-Fi setup, a hotspot of its hotspot, as Add setup
    /// does); nil without that record, since a record made from the sighting would replace it. An
    /// unsaved sighting gets a record made from it, saved once the camera starts to move.
    /// Hardware-untested.
    public nonisolated static func target(
        _ nearby: NearbyCamera, onto network: LunaStationNetwork, saved: SavedCamera? = nil
    ) -> ConnectTarget? {
        let id = nearby.savedID ?? nearby.id
        let camera: SavedCamera
        if let saved {
            guard saved.id == id else { return nil }
            camera = saved
        } else {
            guard nearby.savedID == nil else { return nil }
            camera = SavedCamera(
                id: id, integration: LunaCameraSession.integration, advertisedName: nearby.name, model: nearby.model)
        }
        return .addRoute(
            camera,
            RouteDraft(
                kind: network.hotspot ? .phoneHotspot : .infrastructureNetwork, network: network.ssid,
                secret: network.password))
    }

    /// Connects `nearby` straight onto `network`: `connect(_:)` with `target(_:onto:saved:)`. A
    /// saved camera's sighting without its record fails at once, before anything is saved or dialled.
    public func connect(
        _ nearby: NearbyCamera, onto network: LunaStationNetwork, saved: SavedCamera? = nil
    ) -> AsyncStream<ConnectionEvent> {
        if let target = Self.target(nearby, onto: network, saved: saved) { return connect(target) }
        return AsyncStream { continuation in
            continuation.yield(
                .failed(
                    .luna(
                        .other, "route.saved-record-missing",
                        "This camera is already saved. Add the setup to its saved record.")))
            continuation.finish()
        }
    }

    public func forget(_ camera: SavedCamera) async {
        if let id = UUID(uuidString: camera.id) { port.forget(cameraID: id) }
    }

    /// One try at asking `camera` back onto its own Wi-Fi over Bluetooth, as Multiview's close
    /// does for every camera it moved onto a shared network (Kotlin twin, same name). One
    /// backend, one link: an attempt in flight ends first. Nothing but the Wi-Fi role is asked, so
    /// no recording is stopped, and the phone joins no network. A `.deferred` result may be tried
    /// again (`LunaAccessPointReturn.retrying`); the caller keeps the camera in its cleanup record
    /// until one returns. Throws only `CancellationError`. Hardware-untested.
    public func returnToAccessPoint(_ camera: SavedCamera) async throws -> LunaAccessPointReturn {
        guard let id = UUID(uuidString: camera.id) else { return .failed(LunaAccessPointReturn.unsupported) }
        if let attempt = current {
            attempt.continuation.finish()
            cancel(attempt)
        }
        return try await port.returnToAccessPoint(cameraID: id)
    }

    /// The baseline grace for a saved camera: Bluetooth for a few seconds first, because an
    /// advert proves the camera is awake and waking its Wi-Fi is quicker than dialling a sleeping
    /// access point. Only a camera with saved Wi-Fi is dialled after the grace; one without it
    /// stays on the Bluetooth path, which the backend has always taken at once.
    private func waitForSightingIfSaved(_ attempt: Attempt) async {
        guard !attempt.moving, case .saved(let saved, _) = attempt.target, let id = UUID(uuidString: saved.id),
            port.hasSavedWiFi(cameraID: id), !port.hasSeen(id)
        else { return }
        attempt.note = "Looking for the camera"
        report(attempt)
        // A radio that cannot scan still has the saved Wi-Fi route (the baseline did the same).
        guard (try? await port.startScan()) != nil else {
            attempt.note = nil
            return
        }
        graceScans += 1
        defer {
            graceScans -= 1
            // A cancelled grace stops the scan it needed unless a listener still wants it.
            if Task.isCancelled, graceScans == 0, listeners.isEmpty { port.stopScan() }
        }
        let deadline = now().addingTimeInterval(Self.sightingGrace)
        while !port.hasSeen(id), now() < deadline {
            if Task.isCancelled { return }
            do { try await sleep(Self.sightingStep) } catch { return }
        }
        attempt.note = nil
    }

    private func cancel(_ attempt: Attempt) {
        guard current === attempt else { return }
        current = nil
        attempt.task?.cancel()
        port.disconnect()
    }

    private func connected(_ attempt: Attempt, session: LunaCameraSession) {
        guard current === attempt else { return }
        if let expected = attempt.camera.savedSerial, port.connectedSerial != expected {
            port.disconnect()
            failed(attempt, ConnectionFailure.lunaSerialMismatch)
            return
        }
        current = nil
        var services = CameraServices()
        if let media = port.mediaService(for: session.id), media.sessionID == session.id {
            services.register(media, as: (any CameraMediaService).self)
        }
        attempt.continuation.yield(
            .connected(ConnectedCamera(saved: record(attempt), session: session, services: services)))
        attempt.continuation.finish()
    }

    private func failed(_ attempt: Attempt, _ error: Error) {
        guard current === attempt else { return }
        current = nil
        if !(error is CancellationError) {
            var failure =
                error as? ConnectionFailure
                ?? .luna(.other, "unexpected", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            failure.phase = failure.phase ?? attempt.phase
            failure.message = Self.operatorMessage(failure.message)
            let camera: SavedCamera? =
                switch attempt.target {
                case .saved(let camera, _), .addRoute(let camera, _): camera
                case .nearby: nil
                }
            attempt.continuation.yield(
                .failed(StationRoutes.withRouteActions(failure, route: attempt.route, camera: camera)))
        }
        attempt.continuation.finish()
    }

    private func handle(_ event: CameraBackendEvent) {
        switch event {
        case .discovered(let camera):
            let sighting = NearbyCamera(
                id: camera.id.uuidString, name: Self.title(advertised: camera.name), model: LunaModel.familyName,
                routes: [.cameraAccessPoint])
            if let index = sightings.firstIndex(where: { $0.id == sighting.id }) {
                guard sightings[index] != sighting else { break }
                sightings[index] = sighting
            } else {
                sightings.append(sighting)
            }
            for continuation in listeners.values { continuation.yield(sightings) }
        case .phase(let phase):
            if let attempt = current {
                if Self.moves(phase) { moved(attempt) }
                if Self.apply(phase, to: attempt) { report(attempt) }
            }
        case .note(let note):
            // A setup's live text (where the camera is going, the network search) is the card's
            // caption; camera Wi-Fi keeps its phase caption.
            if let attempt = current, attempt.moving {
                attempt.note = note
                report(attempt)
            }
        default: break
        }
        onEvent?(event)
    }

    /// A sighting's name: Luna advertises the last characters of its serial and no model, so the
    /// serial is shown after the neutral family name ("Luna 1A2B3C").
    public static func title(advertised: String) -> String {
        let trimmed = advertised.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return LunaModel.familyName }
        if trimmed.lowercased().contains("luna") { return trimmed }
        return "\(LunaModel.familyName) \(trimmed)"
    }

    /// What the operator reads for a failed attempt: the backend's copy, except time-outs and
    /// dropped links, which read as OpenInstaCine has always shown them (its `friendly()` rules).
    static func operatorMessage(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("timed out") || lower.contains("timeout") {
            return "The camera didn't respond in time. Check Bluetooth, force quit the Insta360 app on every phone near the camera, then try again."
        }
        if lower.contains("disconnected") || lower.contains("camera disappeared") {
            return "The camera ended the connection. Force quit the Insta360 app on every phone near the camera, then try again."
        }
        return raw
    }

    private func report(_ attempt: Attempt) {
        attempt.continuation.yield(
            .progress(
                ConnectionProgress(
                    attempt: attempt.id, phase: attempt.phase, steps: attempt.steps, current: attempt.step,
                    note: attempt.note),
                prompt: attempt.prompt))
    }

    /// Whether the backend reached the network step: past authorization, the camera is about to
    /// be asked onto the setup's network (or is reached there).
    private static func moves(_ phase: CameraConnectionPhase) -> Bool {
        switch phase {
        case .joiningWiFi, .openingVideo, .streaming: true
        default: false
        }
    }

    /// Stores a record made from a sighting once its camera starts to move.
    private func moved(_ attempt: Attempt) {
        guard attempt.moving, let record = attempt.saveOnMove else { return }
        attempt.saveOnMove = nil
        saveRecord(record)
    }

    /// The backend's link phase as the attempt's phase, step and prompt (the same phases
    /// `LunaCameraSession` reports). `false` for phases that are not progress (`idle`).
    private static func apply(_ phase: CameraConnectionPhase, to attempt: Attempt) -> Bool {
        attempt.note = nil
        switch phase {
        case .idle: return false
        case .scanning:
            (attempt.phase, attempt.step, attempt.prompt) = (.link, 0, nil)
            attempt.note = "Looking for the camera"
        case .connecting, .negotiating: (attempt.phase, attempt.step, attempt.prompt) = (.negotiating, 0, nil)
        case .awaitingApproval:
            (attempt.phase, attempt.step, attempt.prompt) = (.awaitingApproval, 0, .approveOnCamera(approve))
        case .readingWiFi, .joiningWiFi:
            (attempt.phase, attempt.step, attempt.prompt) = (.joiningNetwork, 1, nil)
            // The Wi-Fi step's caption is its phase, as the app has always shown it; a setup's
            // step title already says where the camera is going.
            if !attempt.moving { attempt.note = phase == .readingWiFi ? reading : joining }
        case .openingVideo: (attempt.phase, attempt.step, attempt.prompt) = (.link, 2, nil)
        case .streaming: (attempt.phase, attempt.step, attempt.prompt) = (.link, 3, nil)
        }
        return true
    }

    private static func monitorCamera(for target: ConnectTarget) -> MonitorCamera? {
        switch target {
        case .saved(let camera, _), .addRoute(let camera, _):
            UUID(uuidString: camera.id).map {
                var target = MonitorCamera(
                    id: $0, name: camera.advertisedName, model: camera.model, capabilities: [.liveVideo])
                if let device = camera.device, !device.isProvisional { target.savedSerial = device.value }
                return target
            }
        case .nearby(let camera):
            UUID(uuidString: camera.id).map {
                MonitorCamera(id: $0, name: camera.name, model: camera.model, capabilities: [.liveVideo])
            }
        }
    }

    /// The saved record after a connect: the camera's access point (Bluetooth first) as the
    /// preferred route with the network it joined, the verified serial, and the time.
    private func record(_ attempt: Attempt) -> SavedCamera {
        var camera: SavedCamera
        switch attempt.target {
        case .saved(let saved, _), .addRoute(let saved, _): camera = saved
        case .nearby(let nearby):
            camera = SavedCamera(
                id: nearby.savedID ?? nearby.id, integration: id, advertisedName: nearby.name, model: nearby.model)
        }
        if case .addRoute = attempt.target, let route = attempt.route {
            camera = StationRoutes.adding(route, to: camera)
        }
        camera.lastConnected = now()
        if let serial = port.connectedSerial, !serial.isEmpty { camera.device = .durable(serial, integration: id) }
        // The sighting could not say which body it is; the connection read it.
        if let model = port.connectedModel { camera.model = model.name }
        // The camera Wi-Fi the Bluetooth read named (on a setup too: it is read before the move).
        let network = port.joinedNetwork
        if let index = camera.routes.firstIndex(where: { $0.kind == .cameraAccessPoint }) {
            if let network { camera.routes[index].network = network }
        } else {
            camera.routes.insert(
                SavedRoute(key: "ap", kind: .cameraAccessPoint, network: network, bluetooth: true), at: 0)
        }
        // The connect leaves the camera in the role of the route it used.
        camera.extras["lastSetup"] = nil
        if attempt.moving, let route = attempt.route,
            let used = camera.routes.first(where: { $0.key == route.key })
        {
            camera.preferredRoute = used.id
        } else {
            camera.preferredRoute = camera.routes.first { $0.kind == .cameraAccessPoint }?.id
        }
        return camera
    }
}
