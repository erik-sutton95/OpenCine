import Testing

@testable import OpenCineDJI

struct DatalinkTransportTests {
    private let ack: [UInt8] = [15, 128, 1, 0, 0, 0, 0, 142, 1, 0, 0, 0, 0, 0, 0]
    private let window: [UInt8] = [
        0x22, 0x80, 0xB7, 0x11, 0xB8, 0xFF, 1, 0x42,
        0xF0, 0xFF, 0xD8, 0xA9, 0, 0, 0, 0,
        0xF8, 0xFF, 0xF8, 0xFF, 0, 0, 0, 0,
        0xA0, 0xDD, 0xA0, 0xDD, 0, 0, 0, 0, 0, 0,
    ]

    @Test(arguments: [true, false])
    func duplicateHandshakeCannotRestartRegistrationOrRewindTheStream(telemetryFirst: Bool) throws {
        var link = DatalinkTransport(generation: 1, sessionID: 0x1234, baseSequence: 0xB880, identityOnly: false)
        let probePacket = link.probe()
        let probe = try #require(probePacket)
        #expect(Array(probe.prefix(10)) == [0x30, 0x80, 0x34, 0x12, 0, 0, 0, 0x96, 0x80, 0xB8])
        link.receive(telemetryFirst ? window : ack)
        #expect(link.acknowledgement(consumedVideo: nil) == nil)
        #expect(link.registration(subscriptionKeys: []).isEmpty)
        link.receive(telemetryFirst ? ack : window)
        let initial = try #require(link.acknowledgement(consumedVideo: nil))
        #expect(initial.packet == [
            0x22, 0x80, 0x34, 0x12, 0, 0, 4, 0x80,
            0xD8, 0xA9, 0xD8, 0xA9, 0, 0, 0, 0,
            0xF8, 0xFF, 0xF8, 0xFF, 0, 0, 0, 0,
            0xA0, 0xDD, 0xA0, 0xDD, 0, 0, 0, 0, 0, 0,
        ])
        enum Sent: Equatable {
            case command(id: UInt8, udp: UInt16, duml: UInt16, counter: UInt8)
            case ack
        }
        var trace: [Sent] = []
        for step in link.registration(subscriptionKeys: ["camcap_fov"]) {
            switch step {
            case .acknowledge:
                trace.append(.ack)
                link.receive(ack)
                link.receive(window)
            case .command(let frame):
                let sentPacket = link.command(frame)
                let sent = try #require(sentPacket)
                let decoded = try #require(DumlTransport.scanFrames(sent.bytes).first)
                let udp = try #require(DumlTransport.transportSeq(sent.bytes))
                trace.append(.command(id: decoded.cmdId, udp: udp, duml: decoded.seq, counter: sent.bytes[16]))
            }
        }
        #expect(trace == [
            .command(id: 0x81, udp: 0xFFF8, duml: 0xA000, counter: 1), .ack,
            .command(id: 0x88, udp: 0, duml: 0xA001, counter: 2), .ack,
            .command(id: 0xDA, udp: 8, duml: 0xA002, counter: 3), .ack,
            .command(id: 0x99, udp: 16, duml: 0xA003, counter: 4), .ack,
        ])
        #expect(link.registration(subscriptionKeys: []).isEmpty)
        #expect(link.armVideo() == true)
        #expect(link.armVideo() == false)
        link.receive([8, 128, 1, 0, 0, 0, 3, 138])
        link.receive(window)
        let latest = try #require(link.acknowledgement(consumedVideo: 0))
        #expect(Array(latest.packet[8..<24]) == [UInt8](repeating: 0, count: 16))
    }

    @Test func stationSendsOnlyTheIdentityQueryUntilVerified() throws {
        var link = DatalinkTransport(generation: 2, sessionID: 1, baseSequence: 8, identityOnly: true)
        link.receive(ack)
        link.receive(window)
        #expect(link.registration(subscriptionKeys: []).isEmpty)
        #expect(link.command(Commands.appPresenceFrame(seq: 0)) == nil)
        #expect(link.command(Commands.recordStart()) == nil)
        #expect(link.armVideo() == false)
        let queryPacket = link.command(Commands.getWifiSsid())
        let query = try #require(queryPacket)
        #expect(query.sequence == 0xA000)
        link.verifyIdentity()
        #expect(!link.registration(subscriptionKeys: []).isEmpty)
        let registeredPacket = link.command(Commands.appDeviceInfo(seq: 0))
        let registered = try #require(registeredPacket)
        #expect(registered.sequence == 0xA001)
        #expect(DumlTransport.transportSeq(registered.bytes) == 0)
    }

    @Test func retirementDrainsOnlyItsOwnAcceptedWrites() {
        var old = DatalinkTransport(generation: 1, sessionID: 1, baseSequence: 8, identityOnly: false)
        old.receive(ack)
        old.receive(window)
        #expect(old.beginWrite() == true)
        #expect(old.beginWrite() == true)
        #expect(old.retire() == false)
        var replacement = DatalinkTransport(generation: 2, sessionID: 2, baseSequence: 16, identityOnly: false)
        #expect(replacement.beginWrite() == true)
        old.receive(window)
        #expect(old.acknowledgement(consumedVideo: nil) == nil)
        #expect(old.beginWrite() == false)
        #expect(old.finishWrite() == false)
        #expect(old.finishWrite() == true)
        #expect(replacement.finishWrite() == false)
        #expect(replacement.retire() == true)
    }
}
