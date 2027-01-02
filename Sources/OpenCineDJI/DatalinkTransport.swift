/// One UDP bind, from the first probe through the last outstanding write. The
/// shell serializes events and performs IO. No socket, timer or random source
/// participates in packet replay.
package struct DatalinkTransport: Sendable {
    package enum Phase: Sendable {
        case probing, awaitingIdentity, verified, registered, streaming, retiring
    }

    package enum Registration: Sendable {
        case command(Duml.Frame)
        case acknowledge
    }

    package let generation: Int
    package let sessionID: UInt16
    private let baseSequence: UInt16
    private let identityOnly: Bool
    package private(set) var phase = Phase.probing
    package private(set) var admission = DatalinkHandshakeAdmission()
    package private(set) var inboundBeforeAck = 0
    private var udpSequence: UInt16 = 0
    private var dumlSequence: UInt16 = 0xA000
    private var commandCounter: UInt8 = 0
    private var pendingWrites = 0

    package init(generation: Int, sessionID: UInt16, baseSequence: UInt16, identityOnly: Bool) {
        self.generation = generation
        self.sessionID = sessionID
        self.baseSequence = baseSequence
        self.identityOnly = identityOnly
        admission.reset(epoch: generation)
    }

    package var negotiated: Bool { phase != .probing && phase != .retiring }

    package mutating func probe() -> [UInt8]? {
        guard phase == .probing else { return nil }
        defer { udpSequence &+= 8 }
        return DumlTransport.handshakeDatagram(
            sessionId: sessionID, seq: udpSequence, baseSeq: baseSequence)
    }

    /// The first complete pair seeds the TX stream exactly once. Subsequent
    /// telemetry can advance the receive windows, never reset a command sequence.
    package mutating func receive(_ bytes: [UInt8]) {
        guard phase != .retiring else { return }
        if !admission.acknowledged { inboundBeforeAck += 1 }
        admission.receive(bytes, epoch: generation)
        if phase == .probing, let initial = admission.initialCommandSequence {
            udpSequence = initial
            phase = identityOnly ? .awaitingIdentity : .verified
        }
    }

    /// Station discovery calls this only after checking the UDP reply against
    /// the BLE identity and rechecking the command owner's generation.
    package mutating func verifyIdentity() {
        if phase == .awaitingIdentity { phase = .verified }
    }

    /// Registration and subscriptions are fire-and-forget. ACKs are sampled
    /// when sent, so a queued step cannot replay an older cursor.
    package mutating func registration(subscriptionKeys: [String]) -> [Registration] {
        guard phase == .verified else { return [] }
        phase = .registered
        var steps: [Registration] = [
            .command(Commands.appDeviceInfo(seq: 0)), .acknowledge,
            .command(Commands.appPresenceFrame(seq: 0)), .acknowledge,
            .command(Commands.gimbalInit(seq: 0)), .acknowledge,
        ]
        var subID = Commands.firstSubId
        for key in subscriptionKeys {
            steps.append(.command(Commands.subscribe(key: key, subId: subID, seq: 0)))
            subID += 1
        }
        steps.append(.acknowledge)
        return steps
    }

    /// Only the first arm discards the leftover GOP. Repeated enables keep
    /// the depacketizer and the consumed cursor intact.
    package mutating func armVideo() -> Bool {
        guard phase == .registered else { return false }
        phase = .streaming
        return true
    }

    package mutating func command(_ frame: Duml.Frame) -> (sequence: UInt16, bytes: [UInt8])? {
        switch phase {
        case .awaitingIdentity:
            guard frame == Commands.getWifiSsid(id: frame.seq) else { return nil }
        case .registered, .streaming: break
        case .probing, .verified, .retiring: return nil
        }
        var stamped = frame
        stamped.seq = dumlSequence
        dumlSequence &+= 1
        commandCounter &+= 1
        let routing = DumlTransport.routingHeader(seq: udpSequence, cmdCounter: commandCounter)
        let duml = Duml.encode(stamped)
        let header = DumlTransport.transportHeader(
            pktType: DumlTransport.PktType.command.rawValue, payloadLen: routing.count + duml.count,
            sessionId: sessionID, seq: udpSequence)
        udpSequence &+= 8
        return (stamped.seq, header + routing + duml)
    }

    package func acknowledgement(consumedVideo: UInt16?) -> (packet: [UInt8], video: UInt16)? {
        guard negotiated, let windows = admission.ackWindows else { return nil }
        let video = consumedVideo ?? windows.video
        let payload = DumlTransport.ackPayload(
            peerCursor: video, ackedDataCursor: windows.ackedData, extraCursor: windows.extra)
        let header = DumlTransport.transportHeader(
            pktType: DumlTransport.PktType.ack.rawValue, payloadLen: payload.count,
            sessionId: sessionID, seq: 0)
        return (header + payload, video)
    }

    package mutating func beginWrite() -> Bool {
        guard phase != .retiring else { return false }
        pendingWrites += 1
        return true
    }

    /// A true result releases the retiring socket. Every accepted send,
    /// including an untracked ACK or enable, has exactly one completion.
    package mutating func finishWrite() -> Bool {
        precondition(pendingWrites > 0)
        pendingWrites -= 1
        return phase == .retiring && pendingWrites == 0
    }

    package mutating func retire() -> Bool {
        phase = .retiring
        return pendingWrites == 0
    }
}
