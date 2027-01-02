import Foundation

/// The ICC open, a possible recycle and all identification commands share one clock.
struct USBEstablishmentDeadline: Sendable {
    let end: ContinuousClock.Instant

    init(
        timeout: Duration = CameraConnectionTimeout.usbSessionOpen,
        now: ContinuousClock.Instant = .now
    ) {
        end = now + timeout
    }

    init(end: ContinuousClock.Instant) { self.end = end }

    func remaining(at now: ContinuousClock.Instant = .now) throws -> Duration {
        guard now < end else { throw NativeCameraSessionError.timeout("USB camera handshake") }
        return end - now
    }
}

protocol USBEstablishingTransport: CameraTransport {
    var establishmentDeadline: USBEstablishmentDeadline? { get }
    func didEstablish()
}

/// One per physical ICC device, retained across transports that park the same warm session.
/// ICC has no cancellation for a submitted command. A timeout releases the Swift waiter only.
/// The device remains occupied until ICC answers or confirms that the native session has ended.
final class USBDeviceCommandOwner: @unchecked Sendable {
    typealias Reply = Result<PTPIPTransactionResult, any Error>
    private typealias Waiter = CheckedContinuation<PTPIPTransactionResult, any Error>
    private struct Request {
        let id: UUID
        var waiter: Waiter?
    }

    // SAFETY: all mutations and claims of the continuation are serialized by lock.
    private let lock = NSLock()
    private var session: UUID?
    private var pending: Request?
    private let sleep: @Sendable (ContinuousClock.Instant) async throws -> Void

    private static func defaultSleep(until deadline: ContinuousClock.Instant) async throws {
        try await ContinuousClock().sleep(until: deadline)
    }

    init(
        sleep: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = defaultSleep
    ) {
        self.sleep = sleep
    }

    func adopt(_ owner: UUID) throws {
        try lock.withLock {
            guard session == nil, pending == nil else {
                throw NativeCameraSessionError.connectionFailed(
                    "The USB camera is still handling a previous request. Try again or reconnect the cable."
                )
            }
            session = owner
        }
    }

    func release(_ owner: UUID) {
        let waiter = lock.withLock { () -> Waiter? in
            guard session == owner else { return nil }
            session = nil
            defer { pending?.waiter = nil }
            return pending?.waiter
        }
        waiter?.resume(throwing: NativeCameraSessionError.connectionClosed)
    }

    /// Parking a delegate is not a native close. Only a confirmed ICC close can
    /// release a request whose completion might never be delivered.
    func nativeSessionEnded() {
        let waiter = lock.withLock { () -> Waiter? in
            session = nil
            defer { pending = nil }
            return pending?.waiter
        }
        waiter?.resume(throwing: NativeCameraSessionError.connectionClosed)
    }

    func execute(
        owner: UUID, until deadline: ContinuousClock.Instant?, label: String,
        admission: NikonCommandAdmission? = nil,
        submit: (@escaping @Sendable (Reply) -> Void) -> Void
    ) async throws -> PTPIPTransactionResult {
        let id = UUID()
        var timer: Task<Void, Never>?
        defer { timer?.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            do {
                try Task.checkCancellation()
                try admission?.requireCurrent()
                try lock.withLock {
                    guard session == owner, pending == nil else {
                        throw NativeCameraSessionError.connectionClosed
                    }
                    if let deadline, deadline <= .now {
                        throw NativeCameraSessionError.timeout(label)
                    }
                    pending = Request(id: id, waiter: continuation)
                }
            } catch {
                continuation.resume(throwing: error)
                return
            }
            submit { [weak self] result in
                // The timer is scheduled independently. A late reply must not win
                // just because the timer task has not been scheduled yet.
                if let deadline, deadline <= .now {
                    self?.complete(id, .failure(NativeCameraSessionError.timeout(label)))
                } else {
                    self?.complete(id, result)
                }
            }
            if let deadline {
                timer = Task { [weak self, sleep] in
                    do { try await sleep(deadline) } catch { return }
                    self?.expire(id, label: label)
                }
            }
        }
    }

    private func expire(_ id: UUID, label: String) {
        let waiter = lock.withLock { () -> Waiter? in
            guard pending?.id == id else { return nil }
            defer { pending?.waiter = nil }
            return pending?.waiter
        }
        waiter?.resume(throwing: NativeCameraSessionError.timeout(label))
    }

    private func complete(_ id: UUID, _ result: Reply) {
        let waiter = lock.withLock { () -> Waiter? in
            guard pending?.id == id else { return nil }
            defer { pending = nil }
            return pending?.waiter
        }
        waiter?.resume(with: result)
    }
}
