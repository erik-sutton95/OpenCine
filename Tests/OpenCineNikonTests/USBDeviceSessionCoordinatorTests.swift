import Foundation
import Testing

@testable import OpenCineNikon

/// SIMULATED ICC. The test controls physical status and can deliver callbacks late,
/// out of order or more than once, independently of the current Swift adopter.
private final class ScriptedICCDevice: USBSessionDevice, @unchecked Sendable {
    struct Request: Sendable {
        let change: USBSessionChange
        let complete: @Sendable ((any Error)?) -> Void
    }

    let requests = AsyncStream<Request>.makeStream()
    private let lock = NSLock()
    private var current = (open: false, catalogPercent: 0)

    var status: (open: Bool, catalogPercent: Int) { lock.withLock { current } }

    func report(open: Bool, percent: Int = 0) {
        lock.withLock { current = (open, percent) }
    }

    func request(
        _ change: USBSessionChange, completion: @escaping @Sendable ((any Error)?) -> Void
    ) {
        requests.continuation.yield(Request(change: change, complete: completion))
    }
}

@Suite("USB attachment ownership")
struct USBDeviceSessionCoordinatorTests {
    @Test func aRetryKeepsAnEnumeratingPrewarmAndItsOriginalDeadline() async throws {
        let device = ScriptedICCDevice()
        let deadline = USBEstablishmentDeadline()
        let session = USBDeviceSessionCoordinator(device: device) { _ in
            device.report(open: true, percent: 100)
        }
        session.prewarm()
        let owner = UUID()
        let events = AsyncStream<PTPEvent>.makeStream()
        try session.adopt(owner, deadline: deadline, events: events.continuation)
        var requests = device.requests.stream.makeAsyncIterator()
        let prewarm = try #require(await requests.next())
        #expect(prewarm.change == .open)
        device.report(open: true, percent: 42)
        prewarm.complete(nil)

        try await session.open(owner, recycleFirst: true)
        device.requests.continuation.finish()
        #expect(await requests.next() == nil, "Recycling would restart the card scan")
        #expect(device.status.catalogPercent == 100)
        #expect(session.deadline(for: owner)?.end == deadline.end)
        try session.didEstablish(owner)
        #expect(session.deadline(for: owner) == nil)
        session.release(owner)
    }

    @Test func retiredOpenCannotCompleteOrFailItsReplacement() async throws {
        let device = ScriptedICCDevice()
        let session = USBDeviceSessionCoordinator(device: device)
        var requests = device.requests.stream.makeAsyncIterator()
        let original = UUID()
        let replacement = UUID()
        let first = AsyncStream<PTPEvent>.makeStream()
        let second = AsyncStream<PTPEvent>.makeStream()
        let deadline = USBEstablishmentDeadline()
        try session.adopt(original, deadline: deadline, events: first.continuation)
        let opening = Task { try await session.open(original, recycleFirst: false) }
        let old = try #require(await requests.next())
        opening.cancel()
        await #expect(throws: CancellationError.self) { try await opening.value }
        session.release(original)

        try session.adopt(replacement, deadline: deadline, events: second.continuation)
        let retry = Task { try await session.open(replacement, recycleFirst: false) }
        old.complete(NativeCameraSessionError.connectionClosed)
        let current = try #require(await requests.next())
        #expect(current.change == .open)
        old.complete(NativeCameraSessionError.connectionClosed)
        device.report(open: true)
        current.complete(nil)
        try await retry.value
        session.release(original)
        try session.didEstablish(replacement)

        let event = try PTPEvent(payloadBytes: [0x0A, 0xC1, 0, 0, 0, 0])
        session.deliver(event)
        session.release(replacement)
        var retired = first.stream.makeAsyncIterator()
        var live = second.stream.makeAsyncIterator()
        #expect(await retired.next() == nil)
        #expect(await live.next() == event)
    }

    @Test func recycleRequiresAConfirmedCloseAndANewOpenBeforeCommands() async throws {
        let device = ScriptedICCDevice()
        device.report(open: true)
        let session = USBDeviceSessionCoordinator(device: device)
        var requests = device.requests.stream.makeAsyncIterator()
        let owner = UUID()
        let events = AsyncStream<PTPEvent>.makeStream()
        try session.adopt(owner, deadline: USBEstablishmentDeadline(), events: events.continuation)
        let opening = Task { try await session.open(owner, recycleFirst: true) }
        let close = try #require(await requests.next())
        #expect(close.change == .close)
        device.report(open: false)
        // The delegate notification can precede or follow the request completion.
        session.nativeSessionEnded()
        close.complete(nil)
        session.nativeSessionEnded()
        let open = try #require(await requests.next())
        #expect(open.change == .open)
        await #expect(throws: NativeCameraSessionError.self) {
            try await session.execute(
                owner: owner, operation: .getDeviceInfo, transactionID: nil,
                parameters: [], timeout: nil, admission: nil
            ) { _, complete in
                Issue.record("Sent a probe before the open acknowledgement")
                complete(.failure(NativeCameraSessionError.connectionClosed))
            }
        }
        device.report(open: true)
        open.complete(nil)
        try await opening.value
        try session.didEstablish(owner)
        session.release(owner)
    }

    @Test func missingPrewarmTimesOutWithoutDuplicatingTheNativeOpen() async throws {
        let device = ScriptedICCDevice()
        let deadline = USBEstablishmentDeadline()
        let session = USBDeviceSessionCoordinator(device: device) { end in
            #expect(end == deadline.end)
        }
        session.prewarm()
        let owner = UUID()
        let events = AsyncStream<PTPEvent>.makeStream()
        try session.adopt(owner, deadline: deadline, events: events.continuation)
        do {
            try await session.open(owner, recycleFirst: false)
            Issue.record("Opened without ICC's acknowledgement")
        } catch NativeCameraSessionError.timeout {}
        session.release(owner)
        device.requests.continuation.finish()
        var requests = device.requests.stream.makeAsyncIterator()
        let prewarm = try #require(await requests.next())
        #expect(await requests.next() == nil)
        session.detach()
        prewarm.complete(nil)
        #expect(throws: NativeCameraSessionError.self) {
            try session.adopt(UUID(), deadline: deadline, events: events.continuation)
        }
    }

    @Test(arguments: [false, true])
    func lossOfControlEndsCommandsAndEventsEvenWithoutANativeReply(detached: Bool) async throws {
        let device = ScriptedICCDevice()
        device.report(open: true)
        let session = USBDeviceSessionCoordinator(device: device)
        let owner = UUID()
        let events = AsyncStream<PTPEvent>.makeStream()
        try session.adopt(owner, deadline: USBEstablishmentDeadline(), events: events.continuation)
        try await session.open(owner, recycleFirst: false)
        try session.didEstablish(owner)
        let submitted = AsyncStream<Void>.makeStream()
        let command = Task {
            try await session.execute(
                owner: owner, operation: .getDeviceInfo, transactionID: nil,
                parameters: [], timeout: nil, admission: nil
            ) { _, _ in submitted.continuation.yield() }
        }
        var signals = submitted.stream.makeAsyncIterator()
        _ = await signals.next()
        if detached {
            session.detach()
        } else {
            device.report(open: false)
            session.nativeSessionEnded(confirmed: false)
        }
        await #expect(throws: NativeCameraSessionError.self) { try await command.value }
        var stream = events.stream.makeAsyncIterator()
        #expect(await stream.next() == nil)
        #expect(throws: NativeCameraSessionError.self) { try session.didEstablish(owner) }

        let retry = UUID()
        let next = AsyncStream<PTPEvent>.makeStream()
        #expect(throws: NativeCameraSessionError.self) {
            try session.adopt(
                retry, deadline: USBEstablishmentDeadline(), events: next.continuation)
        }
        if !detached {
            // A failed close retires the subscriber. Only the later confirmed
            // close releases the unanswered native command for a new adopter.
            session.nativeSessionEnded()
            try session.adopt(
                retry, deadline: USBEstablishmentDeadline(), events: next.continuation)
            session.release(retry)
        }
    }
}
