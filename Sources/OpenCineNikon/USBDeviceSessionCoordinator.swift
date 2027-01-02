import Foundation

/// ICC owns the physical PTP session. Completion belongs to one particular request,
/// even if its initiating transport has gone away before the callback arrives.
protocol USBSessionDevice: Sendable {
    var status: (open: Bool, catalogPercent: Int) { get }
    func request(
        _ change: USBSessionChange, completion: @escaping @Sendable ((any Error)?) -> Void)
}

enum USBSessionChange { case open, close }

/// One lifetime per attached device object, including the intervals between transports.
/// The browser retains this delegate while an adopter only owns its own subscription.
final class USBDeviceSessionCoordinator: NSObject, @unchecked Sendable {
    private struct Transition: Equatable {
        let id = UUID()
        let change: USBSessionChange
        let requester: UUID?  // nil for attach-time prewarming
    }

    private enum Phase: Equatable {
        case parked
        case changing(Transition)
        case enumerating
        case recycled
        case ready
        case detached
    }

    private enum Update { case changed, timedOut }

    private struct Lease {
        let owner: UUID
        let events: AsyncStream<PTPEvent>.Continuation
        let updates = AsyncStream<Update>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var deadline: USBEstablishmentDeadline?
        var failure: NativeCameraSessionError?
        var nextID: UInt32 = 1
    }

    private let device: any USBSessionDevice
    private let commands: USBDeviceCommandOwner
    private let gate = USBCommandGate()
    private let sleep: @Sendable (ContinuousClock.Instant) async throws -> Void
    // SAFETY: phase and lease are protected by lock. The command owner independently
    // reserves native requests, including those whose Swift waiter has retired.
    private let lock = NSLock()
    private var phase = Phase.parked
    private var lease: Lease?

    init(
        device: any USBSessionDevice,
        sleep: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void =
            USBDeviceCommandOwner.defaultSleep
    ) {
        self.device = device
        self.sleep = sleep
        commands = USBDeviceCommandOwner(sleep: sleep)
    }

    func prewarm() {
        let transition = Transition(change: .open, requester: nil)
        let start = lock.withLock {
            guard case .parked = phase, lease == nil, !device.status.open else { return false }
            phase = .changing(transition)
            return true
        }
        if start { request(transition) }
    }

    func adopt(
        _ owner: UUID, deadline: USBEstablishmentDeadline,
        events: AsyncStream<PTPEvent>.Continuation
    ) throws {
        try lock.withLock {
            if case .detached = phase { throw NativeCameraSessionError.connectionClosed }
            try commands.adopt(owner)
            lease = Lease(owner: owner, events: events, deadline: deadline)
        }
    }

    func deadline(for owner: UUID) -> USBEstablishmentDeadline? {
        lock.withLock { lease?.owner == owner ? lease?.deadline : nil }
    }

    func didEstablish(_ owner: UUID) throws {
        try lock.withLock {
            guard lease?.owner == owner, case .ready = phase else {
                throw NativeCameraSessionError.connectionClosed
            }
            _ = try lease?.deadline?.remaining()
            lease?.deadline = nil
        }
    }

    /// The original handshake budget includes a prior opener, card enumeration,
    /// one requested recycle and identification. Only catalog progress needs polling.
    func open(_ owner: UUID, recycleFirst: Bool) async throws {
        let (deadline, updates) = try lock.withLock {
            guard let lease, lease.owner == owner, let deadline = lease.deadline else {
                throw NativeCameraSessionError.connectionClosed
            }
            return (deadline, lease.updates)
        }
        var changes = updates.stream.makeAsyncIterator()
        while true {
            try Task.checkCancellation()
            let step = try nextStep(owner, deadline: deadline, recycleFirst: recycleFirst)
            switch step {
            case .ready: return
            case .request(let transition): request(transition)
            case .scan:
                try await sleep(min(deadline.end, .now + .milliseconds(250)))
            case .wait:
                let timer = Task { [sleep] in
                    do { try await sleep(deadline.end) } catch { return }
                    updates.continuation.yield(.timedOut)
                }
                defer { timer.cancel() }
                switch await changes.next() {
                case .changed: continue
                case .timedOut: throw NativeCameraSessionError.timeout("USB camera handshake")
                case nil:
                    try Task.checkCancellation()
                    throw NativeCameraSessionError.connectionClosed
                }
            }
        }
    }

    private enum Step {
        case ready
        case request(Transition)
        case scan
        case wait
    }

    /// Reserve a transition under the lock, then issue it outside the lock so a
    /// synchronous completion can reenter. Only a matching callback advances it.
    private func nextStep(_ owner: UUID, deadline: USBEstablishmentDeadline, recycleFirst: Bool)
        throws -> Step
    {
        try lock.withLock {
            guard lease?.owner == owner else { throw NativeCameraSessionError.connectionClosed }
            _ = try deadline.remaining()
            if let failure = lease?.failure { throw failure }
            let changing: Bool
            switch phase {
            case .ready: return .ready
            case .detached: throw NativeCameraSessionError.connectionClosed
            case .changing: changing = true
            case .parked, .enumerating, .recycled: changing = false
            }
            let status = device.status
            let decision = USBICCSessionOpenPolicy.decision(
                hasOpenSession: status.open, prewarmInFlight: changing,
                recycleFirst: recycleFirst, recycleCompleted: phase == .recycled,
                cardScanRunning: (1...99).contains(status.catalogPercent),
                waitedForCardScan: phase == .enumerating)
            switch decision {
            case .waitForPrewarm: return .wait
            case .waitForCardScan:
                phase = .enumerating
                return .scan
            case .failStillOpenAfterRecycle:
                throw NativeCameraSessionError.connectionFailed(
                    "The USB link got stuck. Unplug the cable, plug it back in, and try again.")
            case .adoptExisting:
                phase = .ready
                return .ready
            case .recycleThenOpen, .requestOpen:
                let change: USBSessionChange = decision == .recycleThenOpen ? .close : .open
                let transition = Transition(change: change, requester: owner)
                phase = .changing(transition)
                return .request(transition)
            }
        }
    }

    private func request(_ transition: Transition) {
        device.request(transition.change) { [weak self] error in
            self?.completed(transition, error: error)
        }
    }

    private func completed(_ transition: Transition, error: (any Error)?) {
        lock.withLock {
            guard case .changing(let pending) = phase, pending.id == transition.id else { return }
            phase = .parked
            // A prewarm or a retired owner's completion merely wakes the new
            // adopter. It must decide from the current physical session status.
            if let requester = transition.requester, requester == lease?.owner {
                if let error {
                    lease?.failure = .connectionFailed(
                        "The camera refused the USB session: \(error.localizedDescription)")
                } else {
                    phase = transition.change == .open ? .ready : .recycled
                }
            }
            lease?.updates.continuation.yield(.changed)
        }
    }

    func deliver(_ event: PTPEvent) {
        let events = lock.withLock { lease?.events }
        events?.yield(event)
    }

    func release(_ owner: UUID) {
        lock.withLock {
            guard lease?.owner == owner else { return }
            commands.release(owner)
            // ICC has no cancellation for a submitted transition. Keep it reserved
            // until its own completion, even if a new transport adopts immediately.
            finishLease()
            if case .changing = phase { return }
            phase = .parked
        }
    }

    /// The delegate also reports spontaneous loss of an open ICC session. A
    /// requested close has its own completion and must preserve the recycling lease.
    func nativeSessionEnded(confirmed: Bool = true) {
        lock.withLock {
            switch phase {
            case .changing, .recycled, .detached: return
            case .parked where lease != nil: return
            case .parked, .enumerating, .ready: break
            }
            guard !device.status.open else { return }
            phase = .parked
            if confirmed {
                commands.nativeSessionEnded()
            } else if let lease {
                // A failed close cannot free an unanswered native command.
                commands.release(lease.owner)
            }
            finishLease()
        }
    }

    func detach() {
        lock.withLock {
            phase = .detached
            commands.nativeSessionEnded()
            finishLease()
        }
    }

    private func finishLease() {
        lease?.updates.continuation.finish()
        lease?.events.finish()
        lease = nil
    }

    func execute(
        owner: UUID, operation: PTPOperationCode, transactionID explicitID: UInt32?,
        parameters: [UInt32], timeout: Duration?, admission: NikonCommandAdmission?,
        submit: (Data, @escaping @Sendable (USBDeviceCommandOwner.Reply) -> Void) -> Void
    ) async throws -> PTPIPTransactionResult {
        let queued = ContinuousClock.now
        try await gate.wait()
        defer { gate.signal() }
        try Task.checkCancellation()
        try admission?.requireCurrent()
        let (id, end) = try lock.withLock {
            guard lease?.owner == owner, case .ready = phase, let next = lease?.nextID else {
                throw NativeCameraSessionError.connectionClosed
            }
            if explicitID == nil { lease?.nextID = next == .max ? 1 : next + 1 }
            return (explicitID ?? next, lease?.deadline?.end ?? timeout.map { .now + $0 })
        }
        // Encode before the command owner's final admission and deadline checks.
        let command = PTPUSBTransaction.commandContainer(
            operationCode: operation, transactionID: id, parameters: parameters)
        let sent = ContinuousClock.now
        var result = try await commands.execute(
            owner: owner, until: end, label: "USB \(operation) transaction", admission: admission
        ) { complete in
            submit(command, complete)
        }
        result.timing = PTPCommandTiming(queued: queued, sent: sent, received: .now)
        return result
    }
}

/// Serialize callers in arrival order. The native reservation can outlive a gate
/// turn when an ICC command times out, in which case the command owner refuses reuse.
private final class USBCommandGate: @unchecked Sendable {
    private typealias Waiter = CheckedContinuation<Void, any Error>
    // SAFETY: lock serializes admission, handoff and removal of cancelled waiters.
    private let lock = NSLock()
    private var busy = false
    private var waiters: [(id: UUID, waiter: Waiter)] = []

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let immediate: Result<Void, any Error>? = lock.withLock {
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if busy {
                        waiters.append((id, continuation))
                        return nil
                    }
                    busy = true
                    return .success(())
                }
                if let immediate { continuation.resume(with: immediate) }
            }
        } onCancel: {
            let removed: Waiter? = lock.withLock {
                guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: index).waiter
            }
            removed?.resume(throwing: CancellationError())
        }
    }

    func signal() {
        let next: Waiter? = lock.withLock {
            if !waiters.isEmpty { return waiters.removeFirst().waiter }
            busy = false
            return nil
        }
        next?.resume()
    }
}
