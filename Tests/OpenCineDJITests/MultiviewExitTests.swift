import OpenCineDJI
import Testing

/// Twin of Kotlin `MultiviewExitTest`.
@Suite struct MultiviewExitTests {
    private func reply(_ payload: [UInt8], opcode: UInt8 = 0x45) -> Duml.Frame {
        Duml.Frame(sender: 7, receiver: 2, seq: 1202, flags: 0x80, cmdSet: 7, cmdId: opcode, payload: payload)
    }

    @Test func firstExitRetriesCapturedReplyAfterClosingTheAttempt() async {
        var attempts = 0
        var closes = 0
        var waits = 0
        var apCommands = 0
        let restored = await restoreCameraWiFiWithRetry(waitBetween: {
            waits += 1
            #expect(attempts == closes)
        }) {
            attempts += 1
            defer { closes += 1 }
            guard try MultiviewPairing.acceptsReply(reply(attempts == 1 ? [0, 6] : [0, 1]), sequence: 1202)
            else { return false }
            apCommands += 1
            return true
        }
        #expect(restored)
        #expect(attempts == 2)
        #expect(waits == 1)
        #expect(apCommands == 1)
        #expect(closes == 2)
    }

    @Test func repeatedDeferralStopsAtThreeAttempts() async {
        var attempts = 0
        let restored = await restoreCameraWiFiWithRetry(waitBetween: {}) {
            attempts += 1
            return try MultiviewPairing.acceptsReply(reply([0, 6]), sequence: 1202)
        }
        #expect(!restored)
        #expect(attempts == 3)
    }

    @Test func otherRejectionsAndFailedAPCommandsDoNotRetry() async {
        for pairingRejected in [true, false] {
            var attempts = 0
            let restored = await restoreCameraWiFiWithRetry(waitBetween: {
                Issue.record("Unexpected retry")
            }) {
                attempts += 1
                if pairingRejected { _ = try MultiviewPairing.acceptsReply(reply([0, 3]), sequence: 1202) }
                return false
            }
            #expect(!restored)
            #expect(attempts == 1)
        }
    }

    @Test func approvalRequiresMatchingOpcodeSequenceAndExactReply() throws {
        #expect(try MultiviewPairing.acceptsReply(reply([0, 1]), sequence: 1202))
        #expect(try !MultiviewPairing.acceptsReply(reply([0, 1]), sequence: 1203))
        #expect(try !MultiviewPairing.acceptsReply(reply([0, 1], opcode: 0x39), sequence: 1202))
        #expect(try !MultiviewPairing.acceptsReply(reply([0, 2]), sequence: 1202))
        #expect(throws: MultiviewFailure.rejected) {
            try MultiviewPairing.acceptsReply(reply([0, 3]), sequence: 1202)
        }
    }

    @Test func cancellationDoesNotBecomeAReportedSuccess() async {
        var attempts = 0
        let restored = await restoreCameraWiFiWithRetry(waitBetween: {}) {
            attempts += 1
            throw CancellationError()
        }
        #expect(!restored)
        #expect(attempts == 1)
    }

    @Test func setupTriesADeferredPairingAndADroppedLinkAgain() async throws {
        struct Dropped: Error {}
        var failures: [any Error] = [MultiviewFailure.pairingDeferred, Dropped()]
        var waits: [String] = []
        let client = try await CameraLinkRetry.run(
            retries: { $0 is Dropped || $0 as? MultiviewFailure == .pairingDeferred },
            wait: { waits.append(CameraLinkRetry.progress(retry: $0, deferred: $1 is MultiviewFailure)) }
        ) {
            if !failures.isEmpty { throw failures.removeFirst() }
            return "paired"
        }
        #expect(client == "paired")
        #expect(
            waits == [
                "Camera is not ready to pair · trying again (2 of 3)",
                "Camera dropped Bluetooth · trying again (3 of 3)",
            ])
    }

    @Test func aRefusedPairingIsFinal() async {
        var attempts = 0
        await #expect(throws: MultiviewFailure.rejected) {
            try await CameraLinkRetry.run(
                retries: { $0 as? MultiviewFailure == .pairingDeferred },
                wait: { _, _ in Issue.record("Unexpected retry") }
            ) {
                attempts += 1
                throw MultiviewFailure.rejected
            }
        }
        #expect(attempts == 1)
    }

    @Test(arguments: [true, false])
    func aMissingIdentityReplyWakesCameraWiFiOnceAndAsksAgain(wakeAnswers: Bool) async throws {
        var sent: [Duml.Frame] = []
        var sequence: UInt16 = 0
        func isWake(_ frame: Duml.Frame) -> Bool { frame.cmdSet == 0x53 && frame.cmdId == 0x10 }
        let identity = try await StationIdentity.read(
            next: {
                sequence += 1
                return sequence
            },
            exchange: { frame, _ in
                sent.append(frame)
                if isWake(frame) ? !wakeAnswers : sent.count == 1 { throw MultiviewFailure.timeout }
                var reply = frame
                reply.payload = [0, 65, 66]
                return reply
            }, pause: { _ in }, log: { _ in })
        #expect(identity == [0, 65, 66])
        #expect(sent.map(isWake) == [false, true, false])
        #expect(sent.map(\.seq) == [1, 2, 3])
    }

    @Test func anIdentityRefusalIsNotAskedAgain() async {
        var asked = 0
        await #expect(throws: MultiviewFailure.rejected) {
            _ = try await StationIdentity.read(
                next: { 1 },
                exchange: { frame, _ in
                    asked += 1
                    var reply = frame
                    reply.payload = [1, 65, 66]
                    return reply
                }, pause: { _ in }, log: { _ in })
        }
        #expect(asked == 1)
    }
}
