#if canImport(CoreVideo)
import CoreVideo
import os

/// Submission admits dependent pictures (VT can buffer a GOP before producing output).
/// Only a decoded IRAP confirms that a damaged reference chain has recovered.
struct MonitorRandomAccess {
    private(set) var submitted: UInt64?
    private(set) var decoded: UInt64?

    mutating func accept(_ sequence: UInt64) {
        guard sequence > (submitted ?? 0) else { return }
        submitted = sequence
    }

    mutating func confirm(_ sequence: UInt64) -> Bool {
        guard submitted == sequence else { return false }
        decoded = sequence
        return true
    }

    func losesReference(at sequence: UInt64) -> Bool {
        sequence >= (submitted ?? 0)
    }
}

/// Each submission carries just the sink generation. A delayed decoder cannot
/// borrow a replacement relay's callback or keep a retired relay alive.
final class MonitorIdentityFrames: Sendable {
    typealias Sink = @Sendable (CVPixelBuffer) -> Void
    private struct State: Sendable {
        var generation: UInt64 = 0
        var sink: Sink?
        var closed = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var generation: UInt64 { state.withLock { $0.generation } }
    var sink: Sink? {
        get { state.withLock { $0.sink } }
        set { replace(newValue, closing: false) }
    }

    func close() { replace(nil, closing: true) }

    private func replace(_ next: Sink?, closing: Bool) {
        // Release captures outside the lock too. A deinitializer may reenter the host.
        let old: Sink? = state.withLock {
            guard !$0.closed else { return nil }
            let old = $0.sink
            $0.generation &+= 1
            $0.sink = next
            $0.closed = closing
            return old
        }
        withExtendedLifetime(old) {}
    }

    func deliver(_ buffer: CVPixelBuffer, generation: UInt64) {
        let callback = state.withLock { $0.generation == generation ? $0.sink : nil }
        callback?(buffer)
    }
}
#endif
