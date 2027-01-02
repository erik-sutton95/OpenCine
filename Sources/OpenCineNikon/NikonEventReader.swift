import Foundation

/// A session has one native reader, even when no monitor is attached to a Multiview
/// member. Cancelling a subscription never cancels a socket read or the USB iterator.
final class NikonEventReader: Sendable {
    private let inbox = Inbox()
    private let reader: Task<Void, Never>

    init(read: @escaping @Sendable () async throws -> PTPEvent) {
        reader = Task { [inbox] in
            while !Task.isCancelled {
                do {
                    inbox.deliver(try await read())
                } catch NativeCameraSessionError.timeout {
                    continue
                } catch {
                    inbox.finish(error)
                    return
                }
            }
        }
    }

    deinit { close() }

    func next() async throws -> PTPEvent { try await inbox.next() }

    func close() {
        inbox.finish(NativeCameraSessionError.connectionClosed)
        reader.cancel()
    }

    /// The link is lent to one monitor at a time. Buffer the newest events between loans
    /// and between reads. Completion, delivery and cancellation each claim a waiter once.
    private final class Inbox: @unchecked Sendable {
        private typealias Waiter = CheckedContinuation<PTPEvent, any Error>
        private let lock = NSLock()
        private var pending: [PTPEvent] = []
        private var waiters: [(id: UUID, continuation: Waiter)] = []
        private var end: (any Error)?

        func next() async throws -> PTPEvent {
            let id = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let ready: Result<PTPEvent, any Error>? = lock.withLock {
                        if Task.isCancelled { return .failure(CancellationError()) }
                        if let end { return .failure(end) }
                        if !pending.isEmpty { return .success(pending.removeFirst()) }
                        waiters.append((id, continuation))
                        return nil
                    }
                    if let ready { continuation.resume(with: ready) }
                }
            } onCancel: {
                let waiter = self.lock.withLock { () -> Waiter? in
                    guard let index = self.waiters.firstIndex(where: { $0.id == id }) else {
                        return nil
                    }
                    return self.waiters.remove(at: index).continuation
                }
                waiter?.resume(throwing: CancellationError())
            }
        }

        func deliver(_ event: PTPEvent) {
            let waiter = lock.withLock { () -> Waiter? in
                guard end == nil else { return nil }
                if !waiters.isEmpty { return waiters.removeFirst().continuation }
                if pending.count == 64 { pending.removeFirst() }
                pending.append(event)
                return nil
            }
            waiter?.resume(returning: event)
        }

        func finish(_ error: any Error) {
            let waiting = lock.withLock { () -> [Waiter] in
                guard end == nil else { return [] }
                end = error
                pending.removeAll()
                defer { waiters.removeAll() }
                return waiters.map(\.continuation)
            }
            for waiter in waiting { waiter.resume(throwing: error) }
        }
    }
}
