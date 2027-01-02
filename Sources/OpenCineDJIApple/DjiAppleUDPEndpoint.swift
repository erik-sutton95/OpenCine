#if os(iOS)
import Foundation
import Network
import OpenCineDJI
import os

/// All submissions, receive events and retirement run on the UDP queue. The
/// lock also permits main-actor observations and network write completions.
/// Each callback retains its own bind, never the replacement's write count.
final class DjiAppleUDPEndpoint: Sendable {
    let socket: NWConnection
    let video = SoftAPVideoAssembler()
    private let transport: OSAllocatedUnfairLock<DatalinkTransport>

    init(socket: NWConnection, generation: Int, identityOnly: Bool) {
        self.socket = socket
        transport = .init(initialState: DatalinkTransport(
            generation: generation, sessionID: .random(in: 0x1000...0xFFFE),
            baseSequence: UInt16.random(in: 0x1000...0xF000) & 0xFFF8,
            identityOnly: identityOnly))
    }

    var snapshot: DatalinkTransport { transport.withLock { $0 } }

    struct Reception {
        let awaitingAck: Bool
        let advanced: DumlTransport.AckWindows?
        let streaming: Bool
    }

    func receive(_ bytes: [UInt8]) -> Reception? {
        transport.withLock { state in
            guard state.phase != .retiring else { return nil }
            let awaitingAck = !state.admission.acknowledged
            let previous = state.admission.ackWindows?.ackedData
            state.receive(bytes)
            let windows = state.admission.ackWindows
            return Reception(awaitingAck: awaitingAck,
                advanced: windows?.ackedData == previous ? nil : windows,
                streaming: state.phase == .streaming)
        }
    }

    func probe() -> [UInt8]? { transport.withLock { $0.probe() } }

    func registration(subscriptionKeys: [String]) -> [DatalinkTransport.Registration] {
        transport.withLock { state in
            state.verifyIdentity()
            return state.registration(subscriptionKeys: subscriptionKeys)
        }
    }

    func command(_ frame: Duml.Frame) -> (sequence: UInt16, bytes: [UInt8])? {
        transport.withLock { $0.command(frame) }
    }

    var streaming: Bool { transport.withLock { $0.phase == .streaming } }

    func armVideo() {
        if transport.withLock({ $0.armVideo() }) {
            video.resetDepacketizerKeepingCursor()
        }
    }

    func windowAck() -> (packet: [UInt8], video: UInt16)? {
        let consumed = video.consumedSequence
        return transport.withLock { $0.acknowledgement(consumedVideo: consumed) }
    }

    @discardableResult
    func send(_ bytes: [UInt8], completion: (@Sendable (NWError?) -> Void)? = nil) -> Bool {
        guard transport.withLock({ $0.beginWrite() }) else { return false }
        socket.send(content: Data(bytes), completion: .contentProcessed { [transport, socket] error in
            if transport.withLock({ $0.finishWrite() }) { socket.cancel() }
            completion?(error)
        })
        return true
    }

    func retire(finishingWrites: Bool, queue: DispatchQueue) {
        socket.stateUpdateHandler = nil
        let drained = transport.withLock { $0.retire() }
        guard finishingWrites, !drained, case .ready = socket.state else { return socket.cancel() }
        // A path that disappeared may never finish its writes.
        queue.asyncAfter(deadline: .now() + .milliseconds(250)) { [socket] in socket.cancel() }
    }
}
#endif
