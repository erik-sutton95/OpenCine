import Foundation
import Insta360Apple
import Insta360Protocol
import OpenCineCore
import OpenCineMedia

/// A single test driver can wait before or after a SIMULATED operation signals entry.
/// Buffer one wake-up for a burst of state changes. A cancelled wait must abort the test
/// before it sends a reply or releases the operation's independent gate.
@MainActor final class LunaTestSignal {
    private let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    func signal() { events.continuation.yield(()) }

    func wait() async throws {
        var iterator = events.stream.makeAsyncIterator()
        guard await iterator.next() != nil else { throw CancellationError() }
        try Task.checkCancellation()
    }
}

/// A scripted Luna backend behind `LunaIntegration`, for tests: it records scans, connects and
/// forgets, emits the backend's events on demand, and holds each connect until the test finishes
/// it. Like the real backend, a new connect or a disconnect cancels the one in flight.
@MainActor
public final class FakeLunaPort: LunaConnectPort {
    public var eventHandler: ((CameraBackendEvent) -> Void)?
    public var connectedSerial: String?
    /// The body the connection identified, as the backend reads it over Bluetooth.
    public var connectedModel: LunaModel?
    public var joinedNetwork: String?
    public var makeMediaService: ((CameraSessionID) -> (any CameraMediaService)?)?
    /// Thrown by `startScan()` when set (Bluetooth off, for example).
    public var scanFailure: Error?
    /// Cameras this run has heard advertise (the backend's Bluetooth reachability).
    public var seen: Set<UUID> = []
    /// Cameras with saved Wi-Fi credentials in the backend's store.
    public var savedWiFi: Set<UUID> = []
    public private(set) var scans = 0
    public private(set) var scanStops = 0
    public private(set) var connects: [MonitorCamera] = []
    /// The route of every connect, in order.
    public private(set) var routes: [LunaRoute] = []
    /// Wi-Fi and hotspot passwords the backend keeps, by network and kind.
    public private(set) var stations: [LunaStationNetwork] = []
    /// Whether the most recent connect started after the camera had advertised.
    public private(set) var connectSawSighting: Bool?
    public private(set) var disconnects = 0
    public private(set) var forgotten: [UUID] = []
    /// What the next returns to the access point answer, in order; `.returned` once empty.
    public var accessPointReturns: [LunaAccessPointReturn] = []
    /// Every camera asked back onto its own access point, in order.
    public private(set) var returns: [UUID] = []
    /// The camera behind every session this port opens.
    public let camera = FakeLuna()
    private var pending: CheckedContinuation<Void, Error>?
    var onConnect: (() -> Void)?

    /// Wait for a recorded scan, connect or disconnect. A connect is signalled only
    /// after its reply continuation is installed, so a scripted reply cannot be lost.
    private let activity = LunaTestSignal()
    func waitForActivity(_ reached: () -> Bool) async throws {
        while !reached() { try await activity.wait() }
    }

    public init() {}

    public func emit(_ event: CameraBackendEvent) { eventHandler?(event) }

    /// Ends the connect in flight: success, or the error the backend would throw.
    public func finishConnect(throwing error: Error? = nil) {
        let waiter = pending
        pending = nil
        if let error { waiter?.resume(throwing: error) } else { waiter?.resume() }
    }

    public func startScan() async throws {
        scans += 1
        activity.signal()
        if let scanFailure { throw scanFailure }
    }

    public func stopScan() {
        scanStops += 1
        activity.signal()
    }

    public func hasSeen(_ cameraID: UUID) -> Bool { seen.contains(cameraID) }

    public func hasSavedWiFi(cameraID: UUID) -> Bool { savedWiFi.contains(cameraID) }

    public func connect(to camera: MonitorCamera) async throws {
        try await connect(to: camera, route: .cameraWiFi(restoreAccessPoint: false))
    }

    public func connect(to camera: MonitorCamera, route: LunaRoute) async throws {
        cancelPending()
        connects.append(camera)
        routes.append(route)
        connectSawSighting = seen.contains(camera.id)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                pending = $0
                activity.signal()
                onConnect?()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelPending() }
        }
    }

    public func disconnect() {
        disconnects += 1
        cancelPending()
        activity.signal()
    }

    public func openSession() -> LunaCameraSession { camera.makeSession() }
    public func mediaService(for session: CameraSessionID) -> (any CameraMediaService)? {
        makeMediaService?(session)
    }

    public func forget(cameraID: UUID) { forgotten.append(cameraID) }

    /// Like the backend, a return ends the connect in flight first.
    public func returnToAccessPoint(cameraID: UUID) async throws -> LunaAccessPointReturn {
        disconnect()
        returns.append(cameraID)
        return accessPointReturns.isEmpty ? .returned : accessPointReturns.removeFirst()
    }

    public func stationPassword(for network: String, hotspot: Bool) -> String? {
        stations.last { $0.ssid == network && $0.hotspot == hotspot }?.password
    }

    public func saveStation(_ network: LunaStationNetwork) {
        stations.removeAll { $0.ssid == network.ssid && $0.hotspot == network.hotspot }
        stations.append(network)
    }

    private func cancelPending() {
        let waiter = pending
        pending = nil
        waiter?.resume(throwing: CancellationError())
    }
}
