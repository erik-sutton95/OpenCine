import Testing

@testable import OpenCineDJI

struct DatalinkHandshakeAdmissionTests {
    @Test(arguments: [true, false])
    func firstAckEchoesTheObservedWindowsInEitherPacketOrder(telemetryFirst: Bool) {
        var admission = DatalinkHandshakeAdmission()
        for (epoch, reliable, extra): (Int, UInt16, UInt16) in [(1, 0x7FF8, 0), (2, 0, 0x3280)] {
            admission.reset(epoch: epoch)
            let ack = packet(type: 0, count: 15, channel: 1)
            var telemetry = packet(type: 1, count: 34, channel: 0xFFF8)
            telemetry[11] = 0x62
            telemetry[18] = UInt8(truncatingIfNeeded: reliable)
            telemetry[19] = UInt8(reliable >> 8)
            telemetry[26] = UInt8(truncatingIfNeeded: extra)
            telemetry[27] = UInt8(extra >> 8)
            admission.receive(telemetryFirst ? telemetry : ack, epoch: epoch)
            #expect(admission.ackWindows == nil)
            admission.receive(telemetryFirst ? ack : telemetry, epoch: epoch)
            #expect(admission.initialCommandSequence == 0)
            #expect(admission.ackWindows == .init(video: 0x6200, ackedData: reliable, extra: extra,
                hasAckedData: true, hasExtra: true))
        }
    }

    @Test func reliableTrafficDuringHandshakeSurvivesOlderTelemetryAndStaleSockets() {
        var admission = DatalinkHandshakeAdmission()
        admission.reset(epoch: 2)
        var telemetry = packet(type: 1, count: 34, channel: 8)
        telemetry[18] = 0xF8
        telemetry[19] = 0xFF
        admission.receive(telemetry, epoch: 2)
        admission.receive(DumlTransport.transportHeader(
            pktType: 3, payloadLen: 0, sessionId: 1, seq: 0), epoch: 2)
        admission.receive(telemetry, epoch: 2)
        admission.receive(packet(type: 0, count: 15, channel: 1), epoch: 2)
        telemetry[18] = 8
        telemetry[19] = 0
        admission.receive(telemetry, epoch: 1)
        admission.receive(telemetry + [1], epoch: 2)
        #expect(admission.ackWindows?.ackedData == 0)
    }

    @Test func shortAckCannotRegisterBeforeInitialWindow() {
        var admission = DatalinkHandshakeAdmission()
        admission.reset(epoch: 1)
        admission.receive(packet(type: 0, count: 15, channel: 1), epoch: 1)
        #expect(admission.acknowledged)
        #expect(admission.initialCommandSequence == nil)
        admission.receive(packet(type: 1, count: 34, channel: 0x6000), epoch: 1)
        #expect(admission.initialCommandSequence == 0x6008)
    }

    @Test func telemetryBeforeAckStillRequiresBothAndLatchesTheInitialWindow() {
        var admission = DatalinkHandshakeAdmission()
        admission.reset(epoch: 1)
        admission.receive(packet(type: 1, count: 34, channel: 0x6000), epoch: 1)
        #expect(admission.initialCommandSequence == nil)
        admission.receive(packet(type: 0, count: 15, channel: 1), epoch: 1)
        admission.receive(packet(type: 1, count: 34, channel: 0x6010), epoch: 1)
        #expect(admission.initialCommandSequence == 0x6008)
    }

    @Test func longStatusAndOtherPacketTypesCannotSubstituteForWindow() {
        var admission = DatalinkHandshakeAdmission()
        admission.reset(epoch: 1)
        admission.receive(packet(type: 0, count: 15, channel: 1), epoch: 1)
        for input in [
            packet(type: 1, count: 91, channel: 0x6000),
            packet(type: 1, count: 33, channel: 0x6000),
            packet(type: 2, count: 34, channel: 0x6000),
            packet(type: 3, count: 34, channel: 0x6000),
        ] {
            admission.receive(input, epoch: 1)
            #expect(admission.initialCommandSequence == nil)
        }
        admission.receive(packet(type: 1, count: 34, channel: 0x6000), epoch: 1)
        #expect(admission.initialCommandSequence == 0x6008)
    }

    @Test func zeroAndWraparoundAreValidWindowSequences() {
        for (channel, next): (UInt16, UInt16) in [(0, 8), (0xFFF8, 0)] {
            var admission = DatalinkHandshakeAdmission()
            admission.reset(epoch: 1)
            admission.receive(packet(type: 0, count: 15, channel: 1), epoch: 1)
            admission.receive(packet(type: 1, count: 34, channel: channel), epoch: 1)
            #expect(admission.initialCommandSequence == next)
        }
    }

    @Test func retiredEpochCannotAcknowledgeOrSeedReplacement() {
        var admission = DatalinkHandshakeAdmission()
        admission.reset(epoch: 1)
        admission.receive(packet(type: 0, count: 15, channel: 1), epoch: 1)
        admission.reset(epoch: 2)
        admission.receive(packet(type: 1, count: 34, channel: 0x6000), epoch: 1)
        admission.receive(packet(type: 0, count: 15, channel: 1), epoch: 1)
        #expect(!admission.acknowledged)
        #expect(admission.initialCommandSequence == nil)
        admission.receive(packet(type: 1, count: 34, channel: 0x9000), epoch: 2)
        admission.reset(epoch: 1)
        admission.receive(packet(type: 0, count: 15, channel: 1), epoch: 2)
        #expect(admission.initialCommandSequence == 0x9008)
    }

    private func packet(type: UInt8, count: Int, channel: UInt16) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        bytes[6] = type
        bytes[8] = UInt8(truncatingIfNeeded: channel)
        bytes[9] = UInt8(truncatingIfNeeded: channel >> 8)
        return bytes
    }
}
