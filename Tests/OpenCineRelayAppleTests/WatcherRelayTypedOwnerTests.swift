import Foundation
import Network
import OpenCineRelay
import XCTest

@testable import OpenCineRelayApple

@available(macOS 14, *)
@MainActor final class WatcherRelayTypedOwnerTests: XCTestCase {
    func testReadyTransportWithoutHelloTimesOut() async {
        let (ready, signal) = AsyncStream<Void>.makeStream()
        let (failures, failed) = AsyncStream<String>.makeStream()
        let client = RelayAppleClient(
            codec: SharedMonitorRelayCodec(), watcherID: nil, versionMismatchReason: "version",
            journal: { _ in signal.yield(()) },
            sleep: { duration in
                XCTAssertEqual(duration, 15)
                for await _ in ready { break }
                if Task.isCancelled { failed.finish() }
            })
        client.startConnection = { connection, _ in connection.stateUpdateHandler?(.ready) }
        client.onStateChanged = { state in
            if case .failed(let reason) = state { failed.yield(reason) }
        }
        client.connect(to: .hostPort(host: "127.0.0.1", port: 9000))
        var iterator = failures.makeAsyncIterator()
        let failure = await iterator.next()
        XCTAssertNotNil(failure)
        XCTAssertEqual(client.state, .idle)
    }

    func testRealPeerAdmissionDeliversTypedCommandAndReclaimRetiresCapturedConfirmation()
        async throws
    {
        let host = makeHost()
        host.start(
            hostName: "Host", cameraName: "Camera", passcode: "", ceilingIndex: 0,
            allowsControl: true)
        defer { host.stop() }
        let transport = try XCTUnwrap(host.transport)
        let delivered = expectation(description: "actual typed peer command")
        var receipt: WatcherRelayCommandDelivery?
        host.onCommand = { value in
            receipt = value
            delivered.fulfill()
        }
        try transport.queue.sync { try admitAndCommand(transport) }
        await fulfillment(of: [delivered], timeout: 2)
        let captured = try XCTUnwrap(receipt)
        XCTAssertTrue(host.admits(captured))
        host.reclaimControl()
        XCTAssertFalse(
            host.admits(captured),
            "A queued confirmation must retire before the transport queue runs reclaim")
        transport.queue.sync {}
        XCTAssertFalse(host.admits(captured))
    }

    func testQueuedTypedCommandCannotCrossStopAndSameNameReplacement() async throws {
        let host = makeHost()
        host.start(
            hostName: "Host", cameraName: "Camera", passcode: "", ceilingIndex: 0,
            allowsControl: true)
        defer { host.stop() }
        let transport = try XCTUnwrap(host.transport)
        let unexpected = expectation(description: "old peer command")
        unexpected.isInverted = true
        host.onCommand = { _ in unexpected.fulfill() }
        try transport.queue.sync { try admitAndCommand(transport) }
        host.stop()
        host.start(
            hostName: "Host", cameraName: "Camera", passcode: "", ceilingIndex: 0,
            allowsControl: true)
        await fulfillment(of: [unexpected], timeout: 0.1)
        let replacement = try XCTUnwrap(host.transport)
        XCTAssertFalse(transport === replacement)
        let delivered = expectation(description: "successor actual peer command")
        host.onCommand = { value in
            XCTAssertTrue(host.admits(value))
            delivered.fulfill()
        }
        try replacement.queue.sync { try admitAndCommand(replacement) }
        await fulfillment(of: [delivered], timeout: 2)
    }

    func testQueuedCommandCannotCrossActualCameraSourceRetirement() async throws {
        let host = makeHost()
        host.start(
            hostName: "Host", cameraName: "Camera", passcode: "", ceilingIndex: 0,
            allowsControl: true)
        defer { host.stop() }
        let transport = try XCTUnwrap(host.transport)
        let unexpected = expectation(description: "old camera source command")
        unexpected.isInverted = true
        host.onCommand = { _ in unexpected.fulfill() }
        try transport.queue.sync { try admitAndCommand(transport) }
        host.retireSource()
        await fulfillment(of: [unexpected], timeout: 0.1)
        transport.queue.sync {}
        XCTAssertNil(host.applyCommand(.toggleRecording, from: "saved-watcher"))
    }

    func testQueuedApprovalAndDismissalCannotTargetANewerPrompt() async throws {
        let host = makeHost()
        host.bind(WatcherRelayTransport(versionMismatchReason: "version"))
        defer { host.stop() }
        let transport = try XCTUnwrap(host.transport)
        let peers = try transport.queue.sync {
            try ["first", "second"].map { id in
                let peer = WatcherRelayTransport.Peer(
                    conn: NWConnection(host: "127.0.0.1", port: 9000, using: .tcp))
                transport.peers[ObjectIdentifier(peer)] = peer
                let hello = WatcherRelayHello(hostName: "Same name", watcherID: id)
                try transport.onMessage(peer: peer, msg: .init(
                    kind: .hello, payload: JSONEncoder().encode(hello), consumedBytes: 0))
                return peer
            }
        }
        func request(_ index: Int) throws -> RelayHostControl.PendingRequest {
            try transport.queue.sync {
                try transport.onMessage(peer: peers[index], msg: .init(
                    kind: .requestControl, payload: Data(), consumedBytes: 0))
                return try XCTUnwrap(transport.pendingControlRequest).request
            }
        }
        _ = try request(0)
        // Drain Main after the serial transport has published the first prompt.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        let shown = try XCTUnwrap(host.controlPrompt)
        XCTAssertEqual(shown.watcherID, "first")
        let second = try request(1)
        host.grantControl(shown.request)
        host.denyControl(shown.request)
        transport.queue.sync {
            XCTAssertNil(transport.lease.holderWatcherID)
            XCTAssertEqual(transport.pendingControlRequest?.request, second)
        }
        let repeated = try request(1)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(host.controlPrompt?.request, repeated)
        host.denyControl(second)
        host.grantControl(second)
        transport.queue.sync {
            XCTAssertNil(transport.lease.holderWatcherID)
            XCTAssertEqual(transport.pendingControlRequest?.request, repeated)
        }
        host.grantControl(repeated)
        transport.queue.sync {
            XCTAssertEqual(transport.lease.holderWatcherID, "second")
            XCTAssertNil(transport.pendingControlRequest)
        }
    }

    private func makeHost() -> WatcherRelayHost {
        WatcherRelayHost(
            versionMismatchReason: "version", logSubsystem: "com.opencapture.opencine.tests",
            journal: { _ in })
    }
    private nonisolated func admitAndCommand(_ transport: WatcherRelayTransport) throws {
        let peer = WatcherRelayTransport.Peer(
            conn: NWConnection(host: "127.0.0.1", port: 9000, using: .tcp))
        transport.peers[ObjectIdentifier(peer)] = peer
        try transport.onMessage(
            peer: peer,
            msg: .init(
                kind: .hello,
                payload: JSONEncoder().encode(
                    WatcherRelayHello(hostName: "Watcher", watcherID: "saved-watcher")),
                consumedBytes: 0))
        try transport.onMessage(
            peer: peer, msg: .init(kind: .requestControl, payload: Data(), consumedBytes: 0))
        transport.grantControl(try XCTUnwrap(transport.pendingControlRequest).request)
        try transport.onMessage(
            peer: peer,
            msg: .init(
                kind: .command,
                payload: JSONEncoder().encode(WatcherRelayCommand.toggleRecording), consumedBytes: 0
            ))
    }
}
