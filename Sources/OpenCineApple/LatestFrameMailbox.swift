#if canImport(CoreVideo)
import Foundation
import os

/// One frame running on a serial queue and one waiting. Only the wakeup crosses
/// Dispatch, so replacing a frame drops its pixels even when the queue is stalled.
final class LatestFrameMailbox: Sendable {
    struct Ticket: Sendable {
        fileprivate let generation: UInt64
        fileprivate let sequence: UInt64
    }

    typealias Work = @Sendable () -> Void
    private struct Frame: Sendable {
        let position: UInt64
        let process: Work
        var supplement: Work?
    }
    private struct State: Sendable {
        var generation: UInt64 = 0
        var issued: UInt64 = 0
        var admitted: UInt64 = 0
        var position: UInt64 = 0
        var waiting: Frame?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue: DispatchQueue

    init(queue: DispatchQueue) { self.queue = queue }

    /// Reserve before asynchronous decode. Order is independent of clock values,
    /// which may be absent, repeated on repaint, or move backwards on seek.
    func reserve(orderOf upstream: Ticket? = nil) -> Ticket {
        state.withLock {
            // A downstream mailbox shares the frame order, but has its own
            // retirement boundary. Concurrent producers can reach it out of order.
            let sequence = upstream?.sequence ?? ($0.issued &+ 1)
            $0.issued = max($0.issued, sequence)
            return Ticket(generation: $0.generation, sequence: sequence)
        }
    }

    func canAdmit(_ ticket: Ticket) -> Bool {
        state.withLock { $0.generation == ticket.generation && ticket.sequence > $0.admitted }
    }

    func isCurrent(_ ticket: Ticket) -> Bool {
        state.withLock { $0.generation == ticket.generation }
    }

    /// A frame offered after a policy or calibration change must not reuse
    /// a wakeup ahead of that change. A frame already waiting keeps its turn.
    func update(_ change: @escaping Work) {
        state.withLock {
            $0.position &+= 1
            queue.async(execute: change)
        }
    }

    /// A late scope bundle accompanies its own picture or runs after it. It must
    /// never displace a pending picture or follow a newer picture onto the bus.
    func enqueue(_ ticket: Ticket, supplement: Bool = false, _ work: @escaping Work) {
        let replaced: Frame? = state.withLock { state in
            guard ticket.generation == state.generation else { return nil }
            let previous = state.waiting
            if supplement {
                guard ticket.sequence == state.admitted else { return nil }
                if previous != nil {
                    state.waiting?.supplement = work
                    return previous
                }
            } else {
                guard ticket.sequence > state.admitted else { return nil }
                state.admitted = ticket.sequence
            }
            let position = state.position
            state.waiting = Frame(position: position, process: work)
            if previous?.position != position {
                queue.async { [self] in take(position: position, generation: ticket.generation) }
            }
            return previous
        }
        // Deinitializing a capture can reenter the producer.
        withExtendedLifetime(replaced) {}
    }

    private func take(position: UInt64, generation: UInt64) {
        let frame: Frame? = state.withLock {
            guard generation == $0.generation, $0.waiting?.position == position else { return nil }
            let next = $0.waiting
            $0.waiting = nil
            return next
        }
        guard let frame else { return }
        autoreleasepool {
            frame.process()
            if let supplement = frame.supplement, state.withLock({ $0.generation == generation }) {
                supplement()
            }
        }
    }

    /// Retire pending work immediately. The next generation cannot overtake the
    /// worker's history reset, even if a wakeup for the old generation is queued.
    func invalidate(then reset: Work? = nil) {
        let retired = state.withLock {
            $0.generation &+= 1
            let retired = $0.waiting
            $0.waiting = nil
            if let reset { queue.async(execute: reset) }
            return retired
        }
        withExtendedLifetime(retired) {}
    }
}
#endif
