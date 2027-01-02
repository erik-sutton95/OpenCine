#if canImport(CoreVideo)
import Foundation
import os

/// Core Image readback, Metal setup and synchronous VideoToolbox decode can wait
/// on other Dispatch work. Keep those fixtures on a serial Dispatch worker while
/// preserving Swift Testing's task and its attribution of failures.
@globalActor
actor NativeFrameWorker: SerialExecutor {
    static let shared = NativeFrameWorker()
    nonisolated let queue = DispatchQueue(label: "opencine.test.native-frames")
    nonisolated var unownedExecutor: UnownedSerialExecutor { asUnownedSerialExecutor() }

    // The package also runs on macOS 13, before DispatchSerialQueue and ExecutorJob.
    nonisolated func asUnownedSerialExecutor() -> UnownedSerialExecutor { .init(ordinary: self) }

    nonisolated func enqueue(_ job: UnownedJob) {
        queue.async { job.runSynchronously(on: self.unownedExecutor) }
    }
}

/// A mailbox can finish a submission without publishing anything. Observe the end of
/// the work on its serial queue, including the zero-delivery case, without blocking
/// a Swift worker. For a pipeline, drain the upstream owner before its consumer.
struct FrameRecorder<Value: Sendable>: Sendable {
    let queue: DispatchQueue
    private let received = OSAllocatedUnfairLock(initialState: [Value]())

    init(queue: DispatchQueue = DispatchQueue(label: "opencine.test.frames")) {
        self.queue = queue
    }

    func record(_ value: Value) {
        received.withLock { $0.append(value) }
    }

    func finishSubmittedWork() async {
        await withCheckedContinuation { done in
            queue.async { done.resume() }
        }
    }

    func take() async -> [Value] {
        await finishSubmittedWork()
        return received.withLock { values in
            defer { values = [] }
            return values
        }
    }
}
#endif
