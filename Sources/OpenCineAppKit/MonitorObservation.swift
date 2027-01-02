import Observation

/// Wait for a level in main-actor state. Observation fires once, before a mutation returns.
/// Re-read on this actor after the writer finishes, including any reentrant changes. Each
/// waiter has its own cancellation and needs at most one buffered wake-up.
@available(macOS 14, *)
@MainActor package func waitForMonitorState(_ ready: () -> Bool) async throws {
    try Task.checkCancellation()
    guard !ready() else { return }
    let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    defer { signal.finish() }
    var iterator = changes.makeAsyncIterator()
    while !Task.isCancelled {
        if withObservationTracking(ready, onChange: { signal.yield(()) }) { return }
        guard await iterator.next() != nil else { break }
    }
    throw CancellationError()
}
