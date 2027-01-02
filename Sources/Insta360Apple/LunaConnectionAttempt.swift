import CryptoKit
import Foundation
import Insta360Protocol
import OpenCineCore

/// Main-actor ownership changes before any teardown callback can run. Revision is
/// also a stamp for queued network removals and media bindings across idle periods.
@MainActor
final class LunaConnectionSupervisor {
    private(set) var current: LunaConnectionAttempt?
    private(set) var revision = 0

    func replace(with next: LunaConnectionAttempt?) {
        let old = current
        current = next
        revision += 1
        old?.retire()
    }

    func finish(_ attempt: LunaConnectionAttempt) {
        if current === attempt { replace(with: nil) }
    }
}

/// One dial, including its optional Bluetooth bootstrap and LAN candidates. A retry of
/// the camera creates a new owner. A retry of an address replaces only the TCP link.
@MainActor
final class LunaConnectionAttempt {
    private enum Phase { case preparing, verifying, authorized, startingVideo, live, retired }

    let cameraID: UUID
    let route: LunaRoute?
    let expectedSerial: String?
    let clock: HostClock
    private var phase = Phase.preparing
    private var failure: ConnectionFailure?
    private var cancelSetup: (() -> Void)?
    private var bluetooth: LunaBluetooth?
    private var tcp: (any LunaControlLink)?
    private var heartbeat: Task<Void, Never>?
    private var stationKeepAlive: Task<Void, Never>?
    var statusPoll: Task<Void, Never>?
    private var restarting = false
    var stationAuthorization: Data?
    var stationJoinedAt: MonotonicInstant?
    var reachableAt: ContinuousClock.Instant?
    var lastVideoAt: MonotonicInstant?
    var lastTrackFrame: LunaTrackFrame?
    var onMedia: ((LunaMediaPacket) -> Void)?
    var onNotification: ((UCD2Message) -> Void)?
    var onDisconnect: ((String) -> Void)?
    var onLog: ((String) -> Void)?
    var commandOwner: (() -> LunaCommandOwner?)?

    private var sessionKey: SymmetricKey?
    private var bleParser = try! UCD2Reassembler(maximumFrameSize: 1024 * 1024)
    private var counter = LunaRequestCounter()
    private var receivedNonces = Set<Data>()
    private var bleHasNotification = false
    private var approval: UCD2Message?
    private var tcpGreetingSeen = false
    private var tcpGreetingWaiter: CheckedContinuation<Void, Error>?
    private var tcpGreetingTimeout: Task<Void, Never>?
    let stationEvents = LunaStationEvents()
    private let renewalEvents = LunaStationEvents()
    private struct Pending {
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

    init(cameraID: UUID, route: LunaRoute?, expectedSerial: String?, clock: HostClock) {
        self.cameraID = cameraID
        self.route = route
        self.expectedSerial = expectedSerial
        self.clock = clock
    }

    var active: Bool { phase != .retired && failure == nil }
    var authorized: Bool { active && (phase == .authorized || phase == .startingVideo || phase == .live) }
    var live: Bool { active && phase == .live }

    func validate() throws {
        try Task.checkCancellation()
        guard phase != .retired else { throw CancellationError() }
        if let failure { throw failure }
    }

    /// The caller can cancel the dial, and replacement also cancels it while suspended in
    /// a host operation (network join, probe, approval or retry sleep).
    func perform<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try validate()
        let task = Task { @MainActor in
            try self.validate()
            return try await work()
        }
        cancelSetup = { task.cancel() }
        defer { cancelSetup = nil }
        return try await withTaskCancellationHandler {
            let value = try await task.value
            try Task.checkCancellation()
            guard phase != .retired else { throw CancellationError() }
            return value
        } onCancel: { task.cancel() }
    }

    /// Discovery and CoreBluetooth's close-callback bookkeeping outlive a dial. Only
    /// this attempt can write to the leased peripheral or consume its notifications.
    func reachBluetooth(_ radio: LunaBluetooth) async throws {
        try validate()
        bluetooth = radio
        radio.onData = { [weak self] data in
            guard let self, self.active, self.bluetooth != nil, !data.isEmpty else { return }
            self.bleHasNotification = true
            self.receive(self.bleParser.feed(data), fromTCP: false)
        }
        radio.onDisconnect = { [weak self] reason in self?.dropped(reason) }
        try await radio.connect(id: cameraID)
        try validate()
        let deadline = clock.now() + .seconds(5)
        while !bleHasNotification, clock.now() < deadline {
            try await clock.sleep(.milliseconds(50))
            try validate()
        }
    }

    func agreed(_ key: SymmetricKey) {
        if active, bluetooth != nil { sessionKey = key }
    }

    func closeBluetooth() {
        guard let radio = bluetooth else { return }
        bluetooth = nil
        radio.onData = nil
        radio.onDisconnect = nil
        radio.disconnect()
        sessionKey = nil
        approval = nil
        receivedNonces.removeAll()
        stationAuthorization = nil
        stationEvents.finish()
    }

    /// No public command, notification, renewal or video is admitted until identity and
    /// approval both match this candidate. Its callbacks cannot follow a LAN fallback.
    func openControl(
        host: String, localAddress: String?, identity: UUID, serial: String?,
        link: any LunaControlLink = LunaTCPTransport()
    ) async throws -> LunaDeviceInformation {
        try validate()
        guard phase == .preparing, bluetooth == nil else { throw ConnectionFailure.lunaLinkClosed }
        phase = .verifying
        tcp = link
        counter = LunaRequestCounter()
        link.onFrames = { [weak self, weak link] frames in
            guard let self, let link, self.tcp === link else { return }
            self.receive(frames, fromTCP: true)
        }
        link.onDisconnect = { [weak self, weak link] reason in
            guard let self, let link, self.tcp === link else { return }
            self.dropped(reason)
        }
        do {
            let reachableFor = reachableAt.map { ContinuousClock.now - $0 } ?? .zero
            let seconds = Double(reachableFor.components.seconds)
                + Double(reachableFor.components.attoseconds) / 1e18
            onLog?("luna: control link starts \(String(format: "%.1f", seconds)) s after the network was reachable")
            try validate()
            try await link.connect(
                host: host, port: LunaProtocol.defaultPort, localAddress: localAddress, reachableFor: reachableFor)
            try validate()
            try await link.send(LunaProtocol.tcpPreface)
            try validate()
            try await waitForTCPGreeting()
            try validate()
            startHeartbeat(link)
            let info = try LunaProtocol.deviceInformation(
                response: await request(LunaProtocol.deviceInformationRequest(includeSerial: true)))
            try validate()
            guard info.lunaModel != nil else {
                throw ConnectionFailure.luna(
                    .wrongCamera, "wifi.not-luna", "The Wi-Fi device is not a supported Luna camera.",
                    phase: .negotiating)
            }
            if let serial, info.serial != serial { throw ConnectionFailure.lunaSerialMismatch }
            if let expectedSerial, info.serial != expectedSerial { throw ConnectionFailure.lunaSerialMismatch }
            let authorization = try LunaProtocol.authorizationStatus(
                response: await request(LunaProtocol.authorizationCheck(identity: identity)))
            try validate()
            guard authorization == .authorized else {
                throw ConnectionFailure.luna(
                    .notApproved, "approval.missing",
                    "The camera has not approved this iPhone yet. Connect again and accept the request on the camera's screen.",
                    phase: .awaitingApproval)
            }
            phase = .authorized
            return info
        } catch {
            if tcp === link {
                closeControl(stopLive: false)
                phase = .preparing
                failure = nil
            }
            throw error
        }
    }

    func startLive() async throws {
        try validate()
        guard authorized else { throw ConnectionFailure.lunaLinkClosed }
        phase = .startingVideo
        _ = try? await request(LunaProtocol.setAccessCameraFileState(LunaProtocol.shootingViewAccessState))
        _ = try await request(LunaProtocol.startLiveRequest)
        try validate()
        phase = .live
    }

    /// Only one recovery sequence may run on this link. A suspension between
    /// stop and start cannot redirect the remaining requests to a newer dial.
    func restartLive() async throws {
        guard live, !restarting else { return }
        restarting = true
        defer { restarting = false }
        _ = try? await request(LunaProtocol.stopLiveRequest)
        _ = try? await request(LunaProtocol.setAccessCameraFileState(LunaProtocol.shootingViewAccessState))
        _ = try await request(LunaProtocol.startLiveRequest)
    }

    #if DEBUG
        func connect(review camera: LunaReviewCamera) {
            reviewCamera = camera
            phase = .live
        }
    #endif

    func retire() {
        guard phase != .retired else { return }
        let stop = phase == .startingVideo || phase == .live
        phase = .retired
        cancelSetup?()
        cancelSetup = nil
        statusPoll?.cancel()
        stationKeepAlive?.cancel()
        #if DEBUG
            reviewCamera = nil
        #endif
        closeControl(stopLive: stop)
        renewalEvents.finish()
        stationEvents.finish()
        closeBluetooth()
    }

    private func closeControl(stopLive: Bool) {
        heartbeat?.cancel()
        let link = tcp
        tcp = nil
        link?.onFrames = nil
        link?.onDisconnect = nil
        renewalEvents.clear()
        failPending(CancellationError())
        tcpGreetingSeen = false
        if stopLive, let frame = try? LunaProtocol.stopLiveRequest.plainFrame(
            identifier: counter.nextIdentifier(), sequence: counter.nextSequence())
        {
            link?.sendBeforeClosing(frame.raw)
        } else {
            link?.disconnect()
        }
    }

    private func dropped(_ reason: String) {
        dropped(.luna(.linkLost, "link.dropped", reason))
    }

    private func dropped(_ error: ConnectionFailure) {
        guard active else { return }
        let wasLive = live
        failure = error
        failPending(error)
        stationEvents.clear()
        renewalEvents.clear()
        if wasLive { onDisconnect?(error.message) }
    }

    /// While the control link on a setup's network is open, the camera is asked to stay on it.
    func startStationKeepAlive(
        _ network: LunaStationNetwork, firmware: String?, warn: @escaping @MainActor (String) -> Void
    ) async {
        guard authorized else { return }
        stationKeepAlive?.cancel()
        // Queue the first renewal ahead of the optional status reads. A connection
        // with renewal disabled also releases this gate, without sending anything.
        let (started, signal) = AsyncStream<Void>.makeStream()
        let keepAlive = LunaStationKeepAlive(
            send: { [weak self] request in
                signal.finish()
                guard let self else { throw CancellationError() }
                _ = try await self.request(request)
            },
            clock: clock,
            isCurrent: { [weak self] in self?.authorized == true },
            log: { [weak self] in self?.onLog?($0) },
            events: renewalEvents, joinedAt: stationJoinedAt,
            recover: { [weak self] in
                guard let self, self.authorized else { return }
                let failure = ConnectionFailure.luna(
                    .linkLost, "station.renewal-failed",
                    "The camera could not confirm its Wi-Fi connection. Reconnect to the camera.")
                self.dropped(failure)
            })
        stationKeepAlive = Task {
            defer { signal.finish() }
            await keepAlive.run(network, firmware: firmware, warn: warn)
        }
        for await _ in started {}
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

    /// The backend exposes only live requests. Bootstrap and identity checks use this
    /// same correlation table privately, before the live transition.
    @discardableResult
    func request(
        _ request: LunaRequest, timeout: Duration = .seconds(8),
        admission: LunaCommandAdmission? = nil, build: LunaCommandRequestBuilder? = nil,
        didDispatch: LunaCommandDidDispatch? = nil
    ) async throws -> Data {
        try validate()
        if let admission { try admission.require(owner: commandOwner?()) }
        try validate()
        #if DEBUG
            if let reviewCamera {
                let current = try build?() ?? request
                try validate()
                didDispatch?()
                return try reviewCamera.answer(current)
            }
        #endif
        guard tcp != nil || bluetooth != nil else { throw ConnectionFailure.lunaLinkClosed }
        let operation = UUID()
        let id = counter.nextIdentifier()
        let sequence = counter.nextSequence()
        // Nil/direct framing still happens before scheduling, as it did before admission.
        let directFrame =
            admission == nil ? try encodeRequest(request, identifier: id, sequence: sequence) : nil
        let tcpSource = admission == nil ? nil : tcp?.commandSource
        let bluetoothSource = admission == nil ? nil : bluetooth?.commandSource
        let code = request.wireCode
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Data, Error>) in
                let expires = clock.now() + timeout
                let timer = Task { [weak self, clock] in
                    let remaining = expires - clock.now()
                    if remaining > .zero { try? await clock.sleep(remaining) }
                    guard !Task.isCancelled, let self,
                        let entry = self.takePending(id, operation: operation)
                    else { return }
                    entry.continuation.resume(
                        throwing: ConnectionFailure.luna(
                            .timedOut, "command.timeout",
                            "The camera did not answer command \(code)."))
                }
                pending[id] = Pending(
                    operation: operation,
                    continuation: continuation, encrypted: request.requiresEncryption,
                    dispatched: admission == nil,
                    timeout: timer)
                pending[id]?.writer = Task { [weak self] in
                    guard !Task.isCancelled, let self, self.active,
                        self.pending[id]?.operation == operation
                    else { return }
                    do {
                        if let admission {
                            try admission.require(owner: self.commandOwner?())
                            guard self.active, let build, let didDispatch,
                                let waiting = self.pending[id],
                                waiting.operation == operation
                            else { throw LunaCommandAdmissionError.expired }
                            let currentRequest = try build()
                            let frame = try self.encodeRequest(
                                currentRequest, identifier: id, sequence: sequence)
                            let entered: LunaCommandDidDispatch = { [weak self] in
                                guard let self, var entry = self.pending[id],
                                    entry.operation == operation
                                else { return }
                                entry.dispatched = true
                                self.pending[id] = entry
                                didDispatch()
                            }
                            if let tcp = self.tcp, let tcpSource {
                                try await tcp.send(
                                    frame.raw, admission: admission,
                                    source: tcpSource, didDispatch: entered)
                            } else if let bluetooth = self.bluetooth, let bluetoothSource {
                                try await bluetooth.write(
                                    frame.raw, operation: operation, admission: admission,
                                    source: bluetoothSource, didDispatch: entered)
                            } else {
                                throw LunaCommandAdmissionError.expired
                            }
                        } else if let tcp = self.tcp, let directFrame {
                            try await tcp.send(directFrame.raw)
                        } else {
                            guard let bluetooth = self.bluetooth, let directFrame else { throw ConnectionFailure.lunaLinkClosed }
                            try await bluetooth.write(directFrame.raw, operation: operation)
                        }
                        if var entry = self.pending[id], entry.operation == operation {
                            entry.writeCompleted = true
                            self.pending[id] = entry
                            self.finishPendingIfComplete(id, operation: operation)
                        }
                    } catch {
                        if let entry = self.takePending(id, operation: operation) {
                            entry.continuation.resume(throwing: error)
                        }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if let entry = self?.takePending(id, operation: operation) {
                    entry.continuation.resume(throwing: CancellationError())
                }
            }
        }
    }

    private func takePending(_ id: UInt32, operation: UUID) -> Pending? {
        guard let entry = pending[id], entry.operation == operation else { return nil }
        pending.removeValue(forKey: id)
        entry.timeout.cancel()
        if !entry.writeCompleted {
            entry.writer?.cancel()
            // Retire an in-flight BLE chunk on this actor before resuming the caller.
            bluetooth?.cancelWrite(operation)
        }
        return entry
    }

    private func finishPendingIfComplete(_ id: UInt32, operation: UUID) {
        guard let candidate = pending[id], candidate.operation == operation,
            candidate.dispatched, candidate.writeCompleted,
            let response = candidate.response,
            let entry = takePending(id, operation: operation)
        else { return }
        entry.continuation.resume(with: response)
    }

    private func receive(_ frames: [UCD2Frame], fromTCP: Bool) {
        for frame in frames {
            guard active, fromTCP ? tcp != nil : bluetooth != nil else { return }
            do {
                if frame.type == UCD2Frame.heartbeatType, fromTCP {
                    tcpGreetingSeen = true
                    tcpGreetingTimeout?.cancel()
                    tcpGreetingTimeout = nil
                    let waiter = tcpGreetingWaiter
                    tcpGreetingWaiter = nil
                    waiter?.resume()
                    continue
                }
                if frame.type == UCD2Frame.mediaType, fromTCP {
                    guard phase == .startingVideo || phase == .live else { continue }
                    onMedia?(try LunaMediaPacket(frame: frame))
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
                    guard !fromTCP || authorized else { continue }
                    if let result = try? LunaProtocol.stationJoinResult(message.body) {
                        (fromTCP ? renewalEvents : stationEvents).post(.result(result))
                    }
                    continue
                }
                if message.code == LunaProtocol.cameraWiFiStartedCode, !fromTCP {
                    stationEvents.post(.wiFiStarted)
                }
                if message.code >= 8192 {
                    if authorized { onNotification?(message) }
                    continue
                }
                guard
                    message.code == 200 || message.code == 500
                        || message.code == LunaProtocol.wifiBusySwitchingCode,
                    var waiting = pending[message.identifier], waiting.dispatched,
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
                guard pending[message.identifier]?.operation == waiting.operation else { continue }
                pending[message.identifier] = waiting
                finishPendingIfComplete(
                    message.identifier, operation: waiting.operation)
            } catch {
                onLog?("luna: undecodable frame \(error.localizedDescription)")
            }
        }
    }

    private func waitForTCPGreeting() async throws {
        if tcpGreetingSeen { return }
        guard let link = tcp else { throw ConnectionFailure.lunaLinkClosed }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                tcpGreetingWaiter = continuation
                tcpGreetingTimeout = Task { [weak self, clock] in
                    do { try await clock.sleep(.seconds(8)) } catch { return }
                    guard let self, self.tcp === link else { return }
                    self.failPending(ConnectionFailure.luna(
                        .timedOut, "video.greeting-timeout",
                        "The camera did not complete the video connection greeting.",
                        phase: .negotiating))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.tcp === link else { return }
                self.failPending(CancellationError())
            }
        }
    }

    func waitForApproval(identity: UUID) async throws {
        let deadline = clock.now() + .seconds(90)
        while clock.now() < deadline {
            try validate()
            if let approval {
                try LunaProtocol.validateAuthorizationNotification(approval)
                return
            }
            let status = try LunaProtocol.authorizationStatus(
                response: await request(LunaProtocol.authorizationCheck(identity: identity)))
            if status == .authorized { return }
            if status != .approvalRequired { throw ConnectionFailure.lunaHeldElsewhere }
            try await clock.sleep(.milliseconds(400))
        }
        throw ConnectionFailure.luna(
            .notApproved, "approval.timeout",
            "Approval timed out. Connect again and tap Allow on the camera's screen.",
            phase: .awaitingApproval)
    }

    private func startHeartbeat(_ link: any LunaControlLink) {
        heartbeat?.cancel()
        heartbeat = Task { [weak self, clock] in
            while !Task.isCancelled {
                do {
                    try await clock.sleep(.seconds(LunaProtocol.heartbeatInterval))
                    guard let self, self.tcp === link, self.active else { return }
                    let frame = try LunaProtocol.heartbeat(sequence: self.counter.nextSequence())
                    try await link.send(frame.raw)
                } catch {
                    if !Task.isCancelled, self?.tcp === link {
                        self?.dropped(
                            "The camera stopped responding to the live connection.")
                    }
                    return
                }
            }
        }
    }

    private func failPending(_ error: Error) {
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
            bluetooth?.cancelWrite(entry.operation)
            entry.continuation.resume(throwing: error)
        }
    }
}
