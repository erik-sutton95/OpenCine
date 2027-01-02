#if canImport(Darwin) && canImport(os)

    import Darwin
    import Foundation
    import os

    private let transportLogger = Logger(
        subsystem: "OpenCineNikon",
        category: "camera-connection"
    )

    /// PTP-IP camera transport: two TCP sockets (command + event) to port 15740, the CIPA DC-005
    /// Init handshake, and PTP-IP packet framing; behind the transaction-level `CameraTransport`
    /// boundary shared with the USB-C transport.
    // SAFETY: `@unchecked Sendable`; `nextTransactionID` is mutated only inside transactions
    // serialized by `transactionGate` (`AsyncSerialGate`); socket I/O is serialized on each
    // `PTPIPSocket`'s own dispatch queue.
    public final class PTPIPTransport: CameraTransport, @unchecked Sendable {
        /// How many times the idle limit a single transaction may run before it is killed regardless
        /// of still-arriving bytes. Generous on purpose: the ceiling is a backstop against a body that
        /// trickles forever, not a second opinion on whether a slow link is worth waiting for.
        public static let idleDeadlineCeilingMultiple: Double = 4

        /// The app's connection journal (OpenZCine: `logConnection`), for transport milestones worth
        /// a line beside the session's own. Assigned once at launch, before any transport exists.
        nonisolated(unsafe) public static var connectionLog: (@Sendable (String) -> Void)?

        private init(
            host: String,
            command: PTPIPSocket,
            event: PTPIPSocket,
            connectionNumber: UInt32,
            cameraName: String?
        ) {
            self.host = host
            self.command = command
            self.event = event
            self.connectionNumber = connectionNumber
            self.cameraName = cameraName
        }

        /// Camera IPv4 address this transport is connected to.
        public let host: String
        /// Connection number assigned by the camera's Init_Command_Ack.
        public let connectionNumber: UInt32
        /// Camera friendly name reported during the Init handshake.
        public let cameraName: String?

        public var kind: CameraTransportKind { .ptpIP }

        private let command: PTPIPSocket
        private let event: PTPIPSocket
        private var nextTransactionID: UInt32 = 1
        private let transactionGate = AsyncSerialGate()

        /// Opens the command + event TCP connections and runs the PTP-IP Init handshake.
        ///
        /// A first dial that fails with no route or a connect timeout (a dozing body whose radio
        /// stopped answering ARP) wakes the body once with `NikonBodyWake` and dials once more.
        /// Both the pairing handshake and the saved-profile reconnect come through here, so both
        /// get the same bounded wake. A body that answers goes on to the normal handshake; one
        /// that stays silent ends with the wake's honest asleep-or-off-network copy.
        ///
        /// `onWakeProgress` hears `.waiting` when the wake starts and `.answered` before the retry
        /// dial, so the progress surface can say the app is waiting for the body instead of
        /// showing a handshake for the whole wait.
        public static func connect(
            host rawHost: String,
            guid: Data,
            friendlyName: String = PTPIPInitiator.friendlyName,
            onWakeProgress: (@Sendable (NikonBodyWake.Progress) -> Void)? = nil
        ) async throws -> PTPIPTransport {
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty else { throw NativeCameraSessionError.noHost }

            let woke = WakeLatch()
            return try await NikonBodyWake.dial(
                host: host,
                isAlive: { await presenceAlive($0) },
                onWake: {
                    woke.set()
                    onWakeProgress?(.waiting)
                },
                dial: {
                    if woke.isSet { onWakeProgress?(.answered) }
                    return try await connectOnce(host: host, guid: guid, friendlyName: friendlyName)
                }
            )
        }

        /// Set once the dial's wake began; the retry dial reads it to report the answer.
        private final class WakeLatch: @unchecked Sendable {
            // SAFETY: every access holds `lock`.
            private let lock = NSLock()
            private var value = false
            var isSet: Bool { lock.withLock { value } }
            func set() { lock.withLock { value = true } }
        }

        /// One full PTP-IP dial. Only the command channel's TCP connect is wrapped as a
        /// `DialFailure`: a handshake refusal means the body is up and must never be woken.
        /// `port` is the PTP-IP port; tests dial a loopback fake camera on an ephemeral one.
        static func connectOnce(
            host: String,
            port: UInt16 = UInt16(ptpIPPort),
            guid: Data,
            friendlyName: String,
            openStream: (@Sendable () throws -> Int32)? = nil,
            now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
        ) async throws -> PTPIPTransport {
            let command = PTPIPSocket(host: host, port: port, label: "command", now: now)
            var event: PTPIPSocket?
            do {
                do {
                    try await command.start(openStream: openStream)
                } catch {
                    throw NikonBodyWake.DialFailure(
                        underlying: error,
                        wakeWorthy: isWakeWorthyDial(error: error, errno: command.lastErrno)
                    )
                }
                let initRequest = try PTPIPInitCommandRequest(
                    guid: guid, friendlyName: friendlyName)
                try await command.send(
                    PTPIPPacket(type: .initCommandRequest, payload: Data(initRequest.payloadBytes))
                )

                let initReply = try await command.readPacket()
                if initReply.type == .initFail {
                    let fail = try PTPIPInitFail(payloadBytes: Array(initReply.payload))
                    throw NativeCameraSessionError.initFailed(fail.reason)
                }
                guard initReply.type == .initCommandAck else {
                    throw NativeCameraSessionError.unexpectedPacket(
                        expected: "Init_Command_Ack",
                        actual: initReply.type
                    )
                }
                let ack = try PTPIPInitCommandAck(payloadBytes: Array(initReply.payload))

                let eventSocket = PTPIPSocket(host: host, port: port, label: "event")
                event = eventSocket
                try await eventSocket.start(openStream: openStream)
                try await eventSocket.send(
                    PTPIPPacket(
                        type: .initEventRequest,
                        payload: Data(
                            PTPIPInitEventRequest(connectionNumber: ack.connectionNumber)
                                .payloadBytes)
                    )
                )
                let eventReply = try await eventSocket.readPacket()
                guard eventReply.type == .initEventAck else {
                    throw NativeCameraSessionError.unexpectedPacket(
                        expected: "Init_Event_Ack",
                        actual: eventReply.type
                    )
                }

                return PTPIPTransport(
                    host: host,
                    command: command,
                    event: eventSocket,
                    connectionNumber: ack.connectionNumber,
                    cameraName: ack.cameraName
                )
            } catch {
                command.close()
                event?.close()
                throw error
            }
        }

        /// The presence-port liveness dial discovery already uses: a bounded connect to 15741 and
        /// hang-up, always sending zero PTP bytes, so it cannot disturb a body on its pairing
        /// wizard or one held by another device.
        private static func presenceAlive(_ host: String) async -> Bool {
            let dialer = PosixNikonDialer(decodePresence: { (_: Data) -> NikonPresence? in nil })
            return await dialer.isAlive(host)
        }

        /// No route to the body, a host the kernel holds as down after a failed address resolution
        /// (EHOSTDOWN, which Darwin returns at once for 20 s), or the connect deadline; a refusal
        /// means the host is up and serving something else, so waking it cannot change the answer.
        static func isWakeWorthyDial(error: Error, errno: Int32) -> Bool {
            if let sessionError = error as? NativeCameraSessionError,
                case .timeout = sessionError
            {
                return true
            }
            switch errno {
            case EHOSTUNREACH, EHOSTDOWN, ENETUNREACH, ETIMEDOUT, ETIME: return true
            default: return false
            }
        }

        /// Minimal Init handshake on the command channel only, used by subnet discovery to identify a
        /// PTP-IP responder without opening a session. Returns the camera name, a placeholder for a
        /// responder that refused the handshake, or nil when nothing answered.
        /// Whether anything is listening on this host's PTP-IP port; connect, observe, close.
        ///
        /// The cheap half of discovery, and the reason a search can now be wide. `probeCameraName`
        /// below sends a real `InitCommandRequest`, which is a PTP conversation the body must answer;
        /// running that against a whole subnet is what kept the sweep pinned to a single /24, because
        /// an Init aimed at a camera sitting in pairing mode knocks it out of it. This sends NO PTP
        /// bytes at all. It cannot tell a camera from anything else on 15740; that is what the Init
        /// pass is for, against the handful of hosts that answer here.
        ///
        /// [verify-on-HW: that a bare connect-and-close leaves a ZR in pairing mode undisturbed. It is
        /// strictly less than the Init this code already aims at 254 hosts every sweep, but the
        /// pairing-mode sensitivity is real and was found the hard way.]
        /// Dials `hosts` on the PTP port, `width` at a time, and reports what each one did.
        ///
        /// The ONE mute sweep. It existed twice; once in the generic discovery service and once in
        /// the infrastructure finder; as two copies of the same sliding window with the same
        /// constants written out twice. Two copies of a scan is two scans to keep in step, and the
        /// half that falls behind is the half that stops finding cameras.
        ///
        /// The window is bounded rather than firing a whole /24 at once: 254 simultaneous connects
        /// are 254 blocked sockets and an ARP request for every address nobody holds.
        public static func scanPorts(
            hosts: [String],
            width: Int = InfrastructureDiscovery.sweepConcurrency,
            timeoutMilliseconds: UInt64 = InfrastructureDiscovery.blindSweepTimeoutMilliseconds
        ) async -> [String: HostProbeVerdict] {
            await withTaskGroup(of: (String, HostProbeVerdict).self) { group in
                var pending = hosts.makeIterator()
                var inFlight = 0
                while inFlight < max(1, width), let host = pending.next() {
                    group.addTask {
                        (
                            host,
                            await probePort(host: host, timeoutMilliseconds: timeoutMilliseconds)
                        )
                    }
                    inFlight += 1
                }
                var verdicts: [String: HostProbeVerdict] = [:]
                for await (host, verdict) in group {
                    verdicts[host] = verdict
                    if let next = pending.next() {
                        group.addTask {
                            (
                                next,
                                await probePort(
                                    host: next, timeoutMilliseconds: timeoutMilliseconds)
                            )
                        }
                    }
                }
                return verdicts
            }
        }

        /// The same probe, keeping WHY it failed.
        ///
        /// A sweep that opens nothing looks identical whether every host refused (nothing listening,
        /// network right), had no route (wrong network), or timed out (unreachable, or the wait was
        /// simply shorter than the network took to answer). The counts separate those, and a sweep is
        /// only worth trusting once they do.
        ///
        /// The verdict is read off the SOCKET, not off the thrown error: every failure here arrives
        /// wrapped in `NativeCameraSessionError`, whose NSError domain is this module's and never
        /// `NSPOSIXErrorDomain`; classifying the wrapper sorted all 254 hosts of a subnet into
        /// "other" and made the whole tally a tautology (field logs, 2026-08-08).
        public static func probePort(
            host rawHost: String,
            timeoutMilliseconds: UInt64 = 250
        ) async -> HostProbeVerdict {
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty else { return .unreachableOther }
            let socket = PTPIPSocket(
                host: host,
                port: UInt16(ptpIPPort),
                label: "reachability",
                timeoutMilliseconds: timeoutMilliseconds
            )
            do {
                try await socket.start()
                socket.close()
                return .open
            } catch {
                let code = socket.lastErrno
                socket.close()
                if case NativeCameraSessionError.timeout = error { return .timeout }
                switch code {
                case ECONNREFUSED: return .refused
                case EHOSTUNREACH: return .noRoute
                case ENETUNREACH: return .noNetwork
                case ETIMEDOUT, ETIME: return .timeout
                case EACCES, EPERM: return .denied
                // Everything else, including running out of descriptors, says something about
                // THIS device, never about the host. It must never count as evidence either way.
                default: return .unreachableOther
                }
            }
        }

        public static func probeCameraName(
            host rawHost: String,
            guid: Data,
            friendlyName: String = PTPIPInitiator.friendlyName,
            timeoutMilliseconds: UInt64 = 1_000
        ) async throws -> String? {
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty else { return nil }

            let command = PTPIPSocket(
                host: host,
                port: UInt16(ptpIPPort),
                label: "discovery",
                timeoutMilliseconds: timeoutMilliseconds
            )
            do {
                try await command.start()
                let initRequest = try PTPIPInitCommandRequest(
                    guid: guid, friendlyName: friendlyName)
                try await command.send(
                    PTPIPPacket(type: .initCommandRequest, payload: Data(initRequest.payloadBytes))
                )
                let initReply = try await command.readPacket()
                command.close()

                if initReply.type == .initCommandAck {
                    let ack = try PTPIPInitCommandAck(payloadBytes: Array(initReply.payload))
                    return ack.cameraName ?? "PTP-IP Camera"
                }
                if initReply.type == .initFail {
                    return "PTP-IP Camera"
                }
                return nil
            } catch {
                command.close()
                return nil
            }
        }

        public func executeTransaction(
            operationCode: PTPOperationCode,
            transactionID explicitTransactionID: UInt32?,
            parameters: [UInt32],
            dataPhase: PTPDataPhase,
            dataOut: Data?,
            deadline: Duration?
        ) async throws -> PTPIPTransactionResult {
            try await executeTransactionAdmitted(
                operationCode: operationCode, transactionID: explicitTransactionID,
                parameters: parameters, dataPhase: dataPhase, dataOut: dataOut,
                deadline: deadline, admission: nil)
        }

        public func executeTransaction(
            operationCode: PTPOperationCode, transactionID: UInt32?, parameters: [UInt32],
            dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?,
            admission: NikonCommandAdmission
        ) async throws -> PTPIPTransactionResult {
            try await executeTransactionAdmitted(
                operationCode: operationCode, transactionID: transactionID,
                parameters: parameters, dataPhase: dataPhase, dataOut: dataOut,
                deadline: deadline, admission: admission)
        }

        private func executeTransactionAdmitted(
            operationCode: PTPOperationCode, transactionID explicitTransactionID: UInt32?,
            parameters: [UInt32], dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?,
            admission: NikonCommandAdmission?
        ) async throws -> PTPIPTransactionResult {
            // Throws `CancellationError` if this task is cancelled while queued; the gate was never
            // acquired, so no `signal()` (the defer below is only registered after acquisition).
            let queued = ContinuousClock.now
            try await transactionGate.wait()
            defer { transactionGate.signal() }
            // Cancelled between acquiring the gate and sending: bail before touching the socket so a
            // stale transaction (e.g. an orphaned live-view fetch after a stall restart) never runs.
            try Task.checkCancellation()
            try admission?.requireCurrent()

            let transactionID = explicitTransactionID ?? nextTransactionID
            if explicitTransactionID == nil {
                nextTransactionID = nextTransactionID == .max ? 1 : nextTransactionID + 1
            }

            let request = PTPOperationRequest(
                dataPhase: dataPhase,
                operationCode: operationCode,
                transactionID: transactionID,
                parameters: parameters
            )
            do {
                let sent = ContinuousClock.now
                var result = try await command.transact(
                    request: request, dataOut: dataOut, deadline: deadline, admission: admission)
                result.timing = PTPCommandTiming(queued: queued, sent: sent, received: .now)
                return result
            } catch NativeCameraSessionError.commandAuthorityExpired {
                // Refused at the queue boundary, before any request bytes.
                throw NativeCameraSessionError.commandAuthorityExpired
            } catch {
                // Even a partial send can leave a late response. Invalidate before releasing
                // the gate, including when a best-effort caller absorbs this error.
                close()
                throw error
            }
        }

        public func nextEvent() async throws -> PTPEvent {
            // Skip any non-event packet the camera pushes on this channel; socket errors (including
            // the benign idle `.timeout`) propagate to the caller's drain loop.
            while true {
                let packet = try await event.readPacket()
                if packet.type == .probeRequest {
                    // Liveness ping (CIPA DC-005): the body treats a missing ProbeResponse as a
                    // dead initiator and closes the whole session; operator-visible as an
                    // "event channel ended" drop. This packet was silently swallowed until now.
                    // [verify-on-HW: the ZR probing cadence and whether answering ends the drops]
                    do {
                        try await event.send(
                            PTPIPPacket(type: .probeResponse, payload: packet.payload))
                    } catch NativeCameraSessionError.timeout {
                        // A partial reply cannot be retried like an idle read.
                        throw NativeCameraSessionError.connectionFailed(
                            "PTP-IP probe response timed out.")
                    }
                    Self.connectionLog?("event-channel liveness probe answered")
                    continue
                }
                if let parsed = try? PTPEvent(from: packet) {
                    return parsed
                }
            }
        }

        public func close() {
            command.close()
            event.close()
        }

        /// Immediately interrupts establishment. Teardown closes the sockets on their queues.
        func interrupt() {
            command.interrupt()
            event.interrupt()
        }
    }

    /// Serializes async transactions: one waiter proceeds at a time, FIFO.
    // SAFETY: `@unchecked Sendable`; all mutable state is guarded by `lock` (`NSLock`).
    final class AsyncSerialGate: @unchecked Sendable {
        private let lock = NSLock()
        private var isAvailable = true
        private var waiters: [(id: UInt64, continuation: CheckedContinuation<Void, any Error>)] = []
        private var nextWaiterID: UInt64 = 0

        /// Waits for exclusive ownership of the gate. Throws `CancellationError` if the task is
        /// cancelled while still queued; in that case the gate was **never acquired** and the caller
        /// must not `signal()`. Cancelled waiters are removed from the queue immediately, so a
        /// cancellation storm (rapid connect/disconnect, live-view restarts) can't leave stale
        /// continuations queued ahead of real commands.
        func wait() async throws {
            let id = makeWaiterID()

            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Void, any Error>) in
                    let action: (() -> Void)?
                    lock.lock()
                    if Task.isCancelled {
                        // The cancellation handler may have already run (before we enqueued); resolve
                        // here so the continuation is never orphaned.
                        action = { continuation.resume(throwing: CancellationError()) }
                    } else if isAvailable {
                        isAvailable = false
                        action = { continuation.resume() }
                    } else {
                        waiters.append((id, continuation))
                        action = nil
                    }
                    lock.unlock()
                    action?()
                }
            } onCancel: {
                let cancelled: CheckedContinuation<Void, any Error>?
                lock.lock()
                if let index = waiters.firstIndex(where: { $0.id == id }) {
                    cancelled = waiters.remove(at: index).continuation
                } else {
                    cancelled = nil
                }
                lock.unlock()
                cancelled?.resume(throwing: CancellationError())
            }
        }

        /// Synchronous (lock use is illegal directly in async contexts).
        private func makeWaiterID() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            nextWaiterID += 1
            return nextWaiterID
        }

        func signal() {
            let next: CheckedContinuation<Void, any Error>?

            lock.lock()
            if waiters.isEmpty {
                isAvailable = true
                next = nil
            } else {
                next = waiters.removeFirst().continuation
            }
            lock.unlock()

            next?.resume()
        }
    }

    // SAFETY: `@unchecked Sendable`; all socket access is serialized on the private
    // `queue` (`DispatchQueue`).
    final class PTPIPSocket: @unchecked Sendable {
        init(
            host: String, port: UInt16, label: String, timeoutMilliseconds: UInt64 = 10_000,
            now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
        ) {
            self.host = host
            self.port = port
            self.label = label
            self.timeoutMilliseconds = timeoutMilliseconds
            self.now = now
        }

        private let host: String
        private let port: UInt16
        private let label: String
        private let timeoutMilliseconds: UInt64
        private let now: @Sendable () -> ContinuousClock.Instant
        private let queue = DispatchQueue(label: "camera.ptpip.socket")
        private let descriptorLock = NSLock()
        private var descriptor: Int32 = -1
        /// Latched by `interrupt()` so a descriptor created AFTER the interrupt (cancellation racing
        /// `connectOnQueue`'s socket() call) is shut down the moment it is stored; the abandoned
        /// attempt can never proceed to a live init on a channel nobody owns.
        private var interruptRequested = false
        private var readBuffer = PTPIPReadBuffer()
        /// Only accessed on the socket queue. No timer can fire after its transaction returns.
        private struct TransactionDeadline {
            let idle: Duration
            let ceiling: ContinuousClock.Instant
            var lastReceive: ContinuousClock.Instant

            init(_ limit: Duration, start: ContinuousClock.Instant) {
                idle = limit
                lastReceive = start
                ceiling = start + limit * PTPIPTransport.idleDeadlineCeilingMultiple
            }

            var expires: ContinuousClock.Instant { min(ceiling, lastReceive + idle) }
        }
        private var transactionDeadline: TransactionDeadline?

        private func checkTransactionDeadline() throws {
            if let transactionDeadline, now() >= transactionDeadline.expires {
                throw NativeCameraSessionError.timeout("PTP-IP transaction")
            }
        }

        /// Reused `recv` scratch (serial-queue-owned); see `receiveOnQueue` for why.
        private var receiveScratch: [UInt8] = []

        /// The errno behind the last `socketError` this socket raised, or 0 if it never raised one.
        ///
        /// `NativeCameraSessionError` carries a sentence, not a code, and a sentence cannot be
        /// counted. The reachability probe reads this to say WHY a host did not answer; nothing else
        /// should; the wrapped message is what a person reads.
        fileprivate private(set) var lastErrno: Int32 = 0

        func start(openStream: (@Sendable () throws -> Int32)? = nil) async throws {
            try await performOnQueue {
                if let openStream {
                    try self.storeDescriptor(openStream())
                } else {
                    try self.connectOnQueue()
                }
            }
        }

        func close() {
            interrupt()
            queue.async { self.closeDescriptor() }
        }

        /// Keep the lock across shutdown so the queue cannot release and recycle this fd
        /// between loading it and interrupting it. Only the queue performs the final close.
        func interrupt() {
            descriptorLock.withLock {
                interruptRequested = true
                if descriptor >= 0 { Darwin.shutdown(descriptor, SHUT_RDWR) }
            }
        }

        /// One queue job owns the transaction, including its monotonic idle clock and ceiling.
        /// Cancellation of a caller cannot strand a reply. Explicit teardown uses shutdown
        /// to wake poll, while the queue retains the descriptor until the job has unwound.
        func transact(
            request: PTPOperationRequest, dataOut: Data?, deadline: Duration?,
            admission: NikonCommandAdmission?
        ) async throws -> PTPIPTransactionResult {
            try await performOnQueue(interruptible: false) {
                let packet = PTPIPPacket(
                    type: .operationRequest, payload: Data(request.payloadBytes))
                let bytes = Data(packet.serializedBytes)
                try admission?.requireCurrent()
                self.transactionDeadline = deadline.map {
                    TransactionDeadline($0, start: self.now())
                }
                defer { self.transactionDeadline = nil }
                try self.sendOnQueue(bytes)
                if let dataOut {
                    let start = PTPDataPayloads.startData(
                        transactionID: request.transactionID, totalLength: UInt64(dataOut.count))
                    let end = PTPDataPayloads.endData(
                        transactionID: request.transactionID, data: dataOut)
                    try self.sendOnQueue(
                        Data(PTPIPPacket(type: .startData, payload: Data(start)).serializedBytes))
                    try self.sendOnQueue(
                        Data(PTPIPPacket(type: .endData, payload: Data(end)).serializedBytes))
                }
                var collector = PTPIPTransactionCollector(request: request)
                while true {
                    let packet = try self.readPacketOnQueue()
                    try self.checkTransactionDeadline()
                    if let result = try collector.consume(packet) { return result }
                }
            }
        }

        func send(_ packet: PTPIPPacket) async throws {
            try await performOnQueue { try self.sendOnQueue(Data(packet.serializedBytes)) }
        }

        func readPacket() async throws -> PTPIPPacket {
            try await performOnQueue { try self.readPacketOnQueue() }
        }

        private func readPacketOnQueue() throws -> PTPIPPacket {
            let header = try readExact(byteCount: 8)
            let headerBytes = Array(header)
            let length = ByteCoding.readUInt32LE(headerBytes, at: 0)
            guard length >= 8 && length <= 128 * 1024 * 1024 else {
                // A length this far out of range means the read cursor is off a packet boundary
                // (reading payload, e.g. JPEG bytes, as a header): a higher-level desync, not
                // framing. Log the raw header + buffer state so the next on-device occurrence is
                // diagnosable; the session recovers via reconnect.
                let hex = headerBytes.map { String(format: "%02X", $0) }.joined(separator: " ")
                transportLogger.error(
                    "PTP-IP desync on \(self.label, privacy: .public): length=\(length, privacy: .public) header=[\(hex, privacy: .public)] buffered=\(self.readBuffer.availableCount, privacy: .public)"
                )
                throw NativeCameraSessionError.invalidPacketLength(length)
            }
            let payloadLength = Int(length) - 8
            let payload: Data
            do {
                payload = payloadLength > 0 ? try readExact(byteCount: payloadLength) : Data()
            } catch NativeCameraSessionError.timeout where transactionDeadline == nil {
                // Only an idle event channel can resume at the next header after a timeout.
                throw NativeCameraSessionError.connectionFailed("Incomplete PTP-IP packet.")
            }
            // Build the packet directly from the parsed header + payload Data. The old
            // serialize-then-reparse roundtrip (`headerBytes + Array(payload)` →
            // `init(serializedBytes:)` → `Data(bytes[8..<length])`) copied the whole JPEG-sized
            // payload three extra times per frame (audit finding: the copy chain).
            let type =
                PTPIPPacketType(rawValue: ByteCoding.readUInt32LE(headerBytes, at: 4)) ?? .unknown
            return PTPIPPacket(type: type, payload: payload)
        }

        private func readExact(byteCount: Int) throws -> Data {
            while readBuffer.availableCount < byteCount {
                let remaining = byteCount - readBuffer.availableCount
                let chunk = try receiveOnQueue(maximumLength: min(max(remaining, 4096), 256 * 1024))
                readBuffer.append(chunk)
            }
            // The loop guarantees the complete range is available.
            return readBuffer.take(byteCount)!
        }

        private func performOnQueue<T>(
            interruptible: Bool = true, _ work: @Sendable @escaping () throws -> T
        ) async throws -> T {
            func run() async throws -> T {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async {
                        do {
                            continuation.resume(returning: try work())
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
            // A started command transaction runs to its response; see `executeTransaction`.
            guard interruptible else { return try await run() }
            // Task cancellation interrupts the blocked syscall instead of letting it run out its
            // own deadline; see `interrupt()`. Without this, cancellation was invisible here and
            // an abandoned attempt kept its socket (and its half-open init at the body) alive for
            // the full poll timeout.
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await run()
            } onCancel: {
                interrupt()
            }
        }

        private func connectOnQueue() throws {
            closeDescriptor()

            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(port).bigEndian
            guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
                throw NativeCameraSessionError.connectionFailed(
                    "Enter a numeric IPv4 camera address. Host names are not supported yet."
                )
            }

            let newDescriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            guard newDescriptor >= 0 else {
                throw socketError(errno, context: "\(label) socket")
            }
            try storeDescriptor(newDescriptor)

            var noDelay: Int32 = 1
            setsockopt(
                newDescriptor,
                IPPROTO_TCP,
                TCP_NODELAY,
                &noDelay,
                socklen_t(MemoryLayout<Int32>.size)
            )

            // Enable TCP keepalive so a half-open connection (camera slept, AP dropped the session)
            // is detected by the stack instead of hanging the read indefinitely. On set, the feed
            // freezing without recovery is the worst outcome; fail fast and let the watchdog restart.
            var keepAlive: Int32 = 1
            setsockopt(
                newDescriptor,
                SOL_SOCKET,
                SO_KEEPALIVE,
                &keepAlive,
                socklen_t(MemoryLayout<Int32>.size)
            )

            // Tune the keepalive timers; Darwin defaults to ~2h idle before the first probe, far too
            // slow for WiFi / iPhone-hotspot drops. Probe after 10s idle, then every 5s, giving up after
            // 4 unacked probes: a dead link surfaces in ~30s instead of hours. The 10s idle probe doubles
            // as periodic traffic that keeps the hotspot's NAT mapping alive while the channel is quiet.
            var keepIdleSeconds: Int32 = 10
            setsockopt(
                newDescriptor, IPPROTO_TCP, TCP_KEEPALIVE, &keepIdleSeconds,
                socklen_t(MemoryLayout<Int32>.size))
            var keepIntervalSeconds: Int32 = 5
            setsockopt(
                newDescriptor, IPPROTO_TCP, TCP_KEEPINTVL, &keepIntervalSeconds,
                socklen_t(MemoryLayout<Int32>.size))
            var keepProbeCount: Int32 = 4
            setsockopt(
                newDescriptor, IPPROTO_TCP, TCP_KEEPCNT, &keepProbeCount,
                socklen_t(MemoryLayout<Int32>.size))

            // A peer-closed socket must surface as a send error, never SIGPIPE (the Android facade
            // already sets this; iOS had silently diverged).
            var noSigPipe: Int32 = 1
            setsockopt(
                newDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe,
                socklen_t(MemoryLayout<Int32>.size))

            // Live-view frames arrive as ~100 KB bursts every frame period; the default receive
            // window under-buffers that on a lossy AP and turns transient congestion into stalled
            // reads. Half a megabyte absorbs several frames of burst without meaningfully delaying
            // loss feedback.
            var receiveBufferBytes: Int32 = 512 * 1024
            setsockopt(
                newDescriptor, SOL_SOCKET, SO_RCVBUF, &receiveBufferBytes,
                socklen_t(MemoryLayout<Int32>.size))

            let flags = fcntl(newDescriptor, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(newDescriptor, F_SETFL, flags | O_NONBLOCK)
            }

            let connectResult = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                    Darwin.connect(
                        newDescriptor,
                        socketAddress,
                        socklen_t(MemoryLayout<sockaddr_in>.size)
                    )
                }
            }

            if connectResult != 0 {
                let code = errno
                guard code == EINPROGRESS else {
                    closeDescriptor()
                    throw socketError(code, context: "\(label) connection")
                }
                try waitForDescriptor(
                    newDescriptor, events: Int16(POLLOUT), label: "\(label) connection")

                var connectError: Int32 = 0
                var connectErrorLength = socklen_t(MemoryLayout<Int32>.size)
                let optionResult = getsockopt(
                    newDescriptor,
                    SOL_SOCKET,
                    SO_ERROR,
                    &connectError,
                    &connectErrorLength
                )
                guard optionResult == 0 else {
                    closeDescriptor()
                    throw socketError(errno, context: "\(label) connection")
                }
                guard connectError == 0 else {
                    closeDescriptor()
                    throw socketError(connectError, context: "\(label) connection")
                }
            }
        }

        private func sendOnQueue(_ data: Data) throws {
            let descriptor = try currentDescriptor()
            var offset = 0
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                while offset < data.count {
                    try waitForDescriptor(
                        descriptor, events: Int16(POLLOUT), label: "\(label) send")
                    let sent = Darwin.send(
                        descriptor, base.advanced(by: offset), data.count - offset, 0)
                    if sent > 0 {
                        offset += sent
                        continue
                    }
                    if sent == 0 {
                        throw NativeCameraSessionError.connectionClosed
                    }
                    let code = errno
                    if code == EINTR || code == EAGAIN || code == EWOULDBLOCK {
                        continue
                    }
                    throw socketError(code, context: "\(label) send")
                }
            }
        }

        private func receiveOnQueue(maximumLength: Int) throws -> Data {
            let descriptor = try currentDescriptor()
            // One scratch buffer per transport, grown to the largest read ever asked for: the old
            // per-recv `[UInt8](repeating: 0, …)` zero-filled up to 256 KiB per call; at ~100 KB
            // × 30 fps that was tens of MB/s of pure allocator+memset churn on the socket queue.
            // Safe without locking: this only runs on the transport's serial queue.
            if receiveScratch.count < maximumLength {
                receiveScratch = [UInt8](repeating: 0, count: maximumLength)
            }
            // Loop rather than recurse: a flaky link can deliver a stream of spurious poll wakeups
            // followed by EAGAIN/EINTR, and recursing per retry once grew the stack until it crashed
            // the socket queue. The loop re-polls (bounded by the descriptor timeout) in constant
            // stack space.
            while true {
                try waitForDescriptor(descriptor, events: Int16(POLLIN), label: "\(label) receive")

                let received = receiveScratch.withUnsafeMutableBytes { rawBuffer in
                    Darwin.recv(descriptor, rawBuffer.baseAddress, maximumLength, 0)
                }
                if received > 0 {
                    // Every delivery restarts the idle clock: this is what lets the transaction
                    // deadline distinguish a link that is slow from one that has stopped.
                    try checkTransactionDeadline()
                    transactionDeadline?.lastReceive = now()
                    return receiveScratch.withUnsafeBytes { rawBuffer in
                        Data(bytes: rawBuffer.baseAddress!, count: received)
                    }
                }
                if received == 0 {
                    throw NativeCameraSessionError.connectionClosed
                }
                let code = errno
                if code == EINTR || code == EAGAIN || code == EWOULDBLOCK {
                    continue
                }
                throw socketError(code, context: "\(label) receive")
            }
        }

        private func waitForDescriptor(_ descriptor: Int32, events: Int16, label: String) throws {
            // Loop rather than recurse on EINTR (and on a wakeup that isn't yet readable): under a
            // signal storm the old recursion grew the stack without bound. The bound is CUMULATIVE
            // across retries; each re-poll used to get the full timeout again, so a stream of
            // spurious wakeups could stretch one "10 s" wait indefinitely (audit finding #13).
            let pollLimit = now() + .milliseconds(min(timeoutMilliseconds, 30_000))
            let deadline = min(pollLimit, transactionDeadline?.expires ?? pollLimit)
            while true {
                let remaining = deadline - now()
                guard remaining > .zero else { throw NativeCameraSessionError.timeout(label) }
                let parts = remaining.components
                let remainingMilliseconds =
                    parts.seconds * 1000
                    + (parts.attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
                var pollDescriptor = pollfd(fd: descriptor, events: events, revents: 0)
                let result = Darwin.poll(&pollDescriptor, 1, Int32(remainingMilliseconds))
                if result > 0 {
                    if (pollDescriptor.revents & events) != 0 {
                        try checkTransactionDeadline()
                        return
                    }
                    if (pollDescriptor.revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                        // Ask the socket WHY before calling it closed. A refused connection wakes a
                        // non-blocking connect with POLLERR and no POLLOUT, and reporting that as
                        // "the connection closed" both loses the errno and tells an operator the
                        // opposite of the truth: nothing was ever there to close. SO_ERROR holds the
                        // real reason, ECONNREFUSED, EHOSTUNREACH, so raise that instead.
                        var pendingError: Int32 = 0
                        var pendingErrorLength = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(
                            descriptor, SOL_SOCKET, SO_ERROR, &pendingError, &pendingErrorLength)
                            == 0,
                            pendingError != 0
                        {
                            throw socketError(pendingError, context: label)
                        }
                        throw NativeCameraSessionError.connectionClosed
                    }
                    // Woke for some other reason without data ready; poll again.
                    continue
                }
                if result == 0 {
                    throw NativeCameraSessionError.timeout(label)
                }
                let code = errno
                if code == EINTR {
                    continue
                }
                throw socketError(code, context: label)
            }
        }

        private func storeDescriptor(_ newDescriptor: Int32) throws {
            try descriptorLock.withLock {
                guard !interruptRequested else {
                    Darwin.close(newDescriptor)
                    throw NativeCameraSessionError.connectionClosed
                }
                descriptor = newDescriptor
            }
        }

        private func currentDescriptor() throws -> Int32 {
            descriptorLock.lock()
            defer { descriptorLock.unlock() }
            guard !interruptRequested, descriptor >= 0 else {
                throw NativeCameraSessionError.connectionClosed
            }
            return descriptor
        }

        private func closeDescriptor() {
            dispatchPrecondition(condition: .onQueue(queue))
            descriptorLock.lock()
            let descriptorToClose = descriptor
            descriptor = -1
            descriptorLock.unlock()

            if descriptorToClose >= 0 {
                Darwin.shutdown(descriptorToClose, SHUT_RDWR)
                Darwin.close(descriptorToClose)
            }
        }

        private func socketError(_ code: Int32, context: String) -> NativeCameraSessionError {
            lastErrno = code
            if code == EACCES {
                return .connectionFailed(
                    "iOS denied \(context) to \(host):\(port). Confirm Local Network is enabled and that the phone is on the camera network."
                )
            }
            if code == ECONNREFUSED {
                return .connectionFailed(
                    "No PTP-IP service answered at \(host):\(port). Confirm the camera is in PC/remote network mode."
                )
            }
            return .connectionFailed("\(context) failed: \(String(cString: strerror(code)))")
        }
    }

#endif
