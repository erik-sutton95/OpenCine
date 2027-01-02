#if canImport(Darwin) && canImport(os)
    import Foundation
    import Testing
    @testable import OpenCineNikon

    @Suite("One-shot in-place establish retry policy")
    struct NativeCameraEstablishRetryTests {

        // Erik's field failure: camera-AP endpoint not ready right after the Wi-Fi join -
        // the TCP connect (or first handshake read) fails, an immediate manual retry works.
        @Test("Transient link failures on a non-pairing attempt are retryable")
        func transientFailuresRetry() {
            let transientErrors: [NativeCameraSessionError] = [
                .connectionFailed("connect refused"),
                .connectionClosed,
                .timeout("Init handshake"),
                .unexpectedPacket(expected: "InitCommandAck", actual: .initFail),
                .invalidPacketLength(3),
                .operationRejected(.openSession, .deviceBusy),
            ]
            for error in transientErrors {
                #expect(
                    NativeCameraSession.isRetryableEstablishFailure(error, requestPairing: false),
                    "expected retryable: \(error)"
                )
            }
        }

        @Test("Init_Fail busy (stale session slot) is retryable, rejected initiator is not")
        func initFailReasonsSplit() {
            // Busy is excluded from the generic 1 s in-place retry: the body TOLD us another
            // initiator holds it, and hammering a session slot mid-handoff wedges the body
            // (audit M5, the two-device brick). It gets its own single retry after a 5 s
            // handoff settle in the connect flow instead.
            #expect(
                !NativeCameraSession.isRetryableEstablishFailure(
                    NativeCameraSessionError.initFailed(.busy), requestPairing: false
                )
            )
            #expect(
                NativeCameraSession.isBusyEstablishFailure(
                    NativeCameraSessionError.initFailed(.busy))
            )
            #expect(
                !NativeCameraSession.isBusyEstablishFailure(
                    NativeCameraSessionError.initFailed(.unspecified))
            )
            #expect(
                NativeCameraSession.isRetryableEstablishFailure(
                    NativeCameraSessionError.initFailed(.unspecified), requestPairing: false
                )
            )
            // The camera actively refused this phone's GUID - the call site has a dedicated
            // "create a Connect to PC profile" recovery path a silent retry would only delay.
            #expect(
                !NativeCameraSession.isRetryableEstablishFailure(
                    NativeCameraSessionError.initFailed(.rejectedInitiator), requestPairing: false
                )
            )
        }

        @Test("Failures with their own fallback or UX are never retried")
        func nonTransientFailuresDoNotRetry() {
            let handledElsewhere: [NativeCameraSessionError] = [
                .savedProfileRequired,
                .pairingRejected,
                .pairingChallengeUnavailable,
                .localNetworkPermissionDenied,
                .noHost,
            ]
            for error in handledElsewhere {
                #expect(
                    !NativeCameraSession.isRetryableEstablishFailure(error, requestPairing: false),
                    "expected not retryable: \(error)"
                )
            }
        }

        // ZR pairing-probe rule: a body sitting on its pairing wizard must never be re-probed -
        // attempt 1 may have knocked it out of pairing mode, and a retry re-fires camera-side
        // pairing prompts. Pairing attempts fail straight through to the operator.
        @Test("No failure is retryable while a pairing handshake was requested")
        func pairingAttemptsNeverRetry() {
            #expect(
                !NativeCameraSession.isRetryableEstablishFailure(
                    NativeCameraSessionError.connectionFailed("connect refused"),
                    requestPairing: true
                )
            )
            #expect(
                !NativeCameraSession.isRetryableEstablishFailure(
                    NativeCameraSessionError.initFailed(.busy), requestPairing: true
                )
            )
        }

        @Test("Cancellation is never retried")
        func cancellationDoesNotRetry() {
            #expect(
                !NativeCameraSession.isRetryableEstablishFailure(
                    CancellationError(), requestPairing: false
                )
            )
        }

        @Test("A silent wake is not retried in place: the bounded wake already asked the network")
        func silentWakeDoesNotRetry() {
            #expect(
                !NativeCameraSession.isRetryableEstablishFailure(
                    NikonBodyWake.SilentError(deviceName: "ZR_6002199"), requestPairing: false
                )
            )
        }

        @Test("Raw socket-layer errors (not session errors) are treated as transient")
        func unknownErrorsRetry() {
            let posixError = NSError(domain: NSPOSIXErrorDomain, code: 61)  // ECONNREFUSED
            #expect(
                NativeCameraSession.isRetryableEstablishFailure(posixError, requestPairing: false)
            )
        }
    }

    /// USB establish over a scripted transport - ICC has already opened the PTP session
    /// (`USBCameraTransport.open` returns only after `hasOpenSession`).
    @Suite("USB establish after ICC session open")
    struct USBEstablishSequenceTests {
        @Test("A successful in-session GetDeviceInfo skips a second PTP OpenSession")
        func skipRedundantOpenSession() async throws {
            let transport = ScriptedUSBTransport { operation, transactionID in
                #expect(operation != .openSession, "ICC already opened the session")
                if operation == .getDeviceInfo {
                    #expect(transactionID == nil, "in-session GetDeviceInfo must not reuse TID 0")
                    return try usbOK(data: zrDeviceInfoBytes())
                }
                return try usbOK()
            }

            let session = try await NativeCameraSession.establish(
                transport: transport,
                host: "usb:zr-handshake-tests",
                cameraName: "Nikon ZR",
                requestPairing: false
            )

            #expect(session.transportKind == .usb)
            #expect(!transport.operations.contains(.openSession))
            #expect(transport.operations.contains(.getDeviceInfo))
            transport.close()
        }

        @MainActor
        @Test("A quiet ICC stream stays usable after a background and foreground transition")
        func foregroundAfterQuietUSB() async throws {
            let transport = ScriptedUSBTransport { operation, _ in
                try usbOK(data: operation == .getDeviceInfo ? zrDeviceInfoBytes() : Data())
            }
            let session = try await NativeCameraSession.establish(
                transport: transport, host: "usb:SIMULATED", cameraName: nil, requestPairing: false)
            defer { session.close() }
            let monitor = NikonMonitorRuntime(link: session, ownsLink: false)
            monitor.startEventDrain(
                receive: { _ in Issue.record("The retired monitor consumed an event") },
                unexpectedEnd: { Issue.record("ICC closed") })
            var reads = transport.reads.stream.makeAsyncIterator()
            _ = await reads.next()
            await monitor.retirePumps()?.value
            // Foreground command traffic must resume before the first event arrives.
            try await session.sendKeepAlive()
            #expect(transport.operations.last == .deviceReady)
            #expect(!transport.didClose)
            let delivered = AsyncStream<PTPEvent>.makeStream()
            monitor.startEventDrain(
                receive: { delivered.continuation.yield($0) },
                unexpectedEnd: { delivered.continuation.finish() })
            let event = try PTPEvent(payloadBytes: [0x0A, 0xC1, 0, 0, 0, 0])
            transport.events.continuation.yield(event)
            var received = delivered.stream.makeAsyncIterator()
            #expect(await received.next() == event)
            await monitor.retirePumps()?.value
        }

        @Test("A missing native reply or transport error cannot trigger a fallback command")
        func unresolvedProbeEndsEstablishment() async {
            for failure in [
                NativeCameraSessionError.timeout("probe"), .connectionFailed("probe failed"),
                .connectionClosed,
            ] {
                let transport = ScriptedUSBTransport { _, _ in throw failure }
                await #expect(throws: NativeCameraSessionError.self) {
                    _ = try await NativeCameraSession.establish(
                        transport: transport, host: "usb:SIMULATED", cameraName: nil,
                        requestPairing: false)
                }
                #expect(transport.operations == [.getDeviceInfo])
                #expect(transport.didClose)
            }
        }

        @Test("ICC open, probe and fallback consume one absolute USB budget")
        func remainingBudgetBoundsEveryCommand() async throws {
            let start = ContinuousClock.now
            let budget = USBEstablishmentDeadline(now: start)
            #expect(try budget.remaining(at: start + .seconds(117)) == .seconds(3))
            #expect(throws: NativeCameraSessionError.self) {
                try budget.remaining(at: start + .seconds(120))
            }
            let transport = ScriptedUSBTransport { operation, _ in
                if operation == .getDeviceInfo { return try sessionNotOpen() }
                throw NativeCameraSessionError.timeout("fallback")
            }
            transport.establishmentDeadline = USBEstablishmentDeadline(timeout: .seconds(35))
            await #expect(throws: NativeCameraSessionError.self) {
                _ = try await NativeCameraSession.establish(
                    transport: transport, host: "usb:SIMULATED", cameraName: nil,
                    requestPairing: false)
            }
            #expect(transport.operations == [.getDeviceInfo, .openSession])
            let limits = transport.deadlines.compactMap { $0 }
            try #require(limits.count == 2)
            #expect(limits[0] <= .seconds(35))
            #expect(limits[1] <= limits[0])
        }

        @Test(
            "After timeout ICC retains the device until it answers or ends the session",
            arguments: [false, true])
        func nativeRequestOutlivesWaiter(nativeClose: Bool) async throws {
            let device = USBDeviceCommandOwner(sleep: { _ in })
            let original = UUID()
            let replacement = UUID()
            try device.adopt(original)
            var reply: (@Sendable (USBDeviceCommandOwner.Reply) -> Void)?
            do {
                _ = try await device.execute(
                    owner: original, until: .now + .seconds(120), label: "probe"
                ) {
                    reply = $0
                }
                Issue.record("The simulated deadline did not end the wait")
            } catch NativeCameraSessionError.timeout {}
            await #expect(throws: NativeCameraSessionError.self) {
                try await device.execute(owner: original, until: nil, label: "fallback") {
                    complete in
                    Issue.record("Sent a second command over an unresolved request")
                    complete(.failure(NativeCameraSessionError.connectionClosed))
                }
            }
            device.release(original)
            #expect(throws: NativeCameraSessionError.self) { try device.adopt(replacement) }
            let lateReply = try #require(reply)
            if nativeClose {
                device.nativeSessionEnded()
            } else {
                lateReply(.success(try usbOK()))
            }
            try device.adopt(replacement)
            let current = try usbOK(data: Data([2]))
            let result = try await device.execute(owner: replacement, until: nil, label: "retry") {
                complete in
                lateReply(.failure(NativeCameraSessionError.connectionClosed))
                complete(.success(current))
            }
            #expect(result == current)
            device.release(replacement)
        }

        @Test("An explicit USB probe refusal sends OpenSession and reports that stage")
        func failedProbeStillOpensSession() async {
            let transport = ScriptedUSBTransport { operation, _ in
                if operation == .openSession {
                    throw NativeCameraSessionError.connectionFailed(
                        "The operation couldn’t be completed. (com.apple.ImageCaptureCore error -21400.)"
                    )
                }
                return try sessionNotOpen()
            }
            let stages = StageLog()

            await #expect(throws: NativeCameraSessionError.self) {
                _ = try await NativeCameraSession.establish(
                    transport: transport,
                    host: "usb:zr-handshake-tests",
                    cameraName: "Nikon ZR",
                    requestPairing: false,
                    onEstablishmentDiagnostic: { stages.append($0) }
                )
            }

            let recorded = stages.snapshot
            #expect(recorded.contains(where: { $0.contains("OpenSession") }))
            #expect(
                USBHandshakeDiagnostic.from(stage: recorded.last { $0.hasPrefix("stage:") } ?? "")
                    == .openSession)
            #expect(transport.didClose)
        }
    }

    extension USBEstablishSequenceTests {
        /// #429: a body recording a movie refuses OpenSession with Access_Denied (0x200F), Nikon
        /// MTP spec (ZR), section 6.2; establish names that refusal so the recovery waits.
        @Test("OpenSession refused while the camera records throws the recording refusal")
        func openSessionRefusedWhileRecording() async {
            let transport = ScriptedUSBTransport { operation, _ in
                if operation == .openSession {
                    return PTPIPTransactionResult(
                        operationResponse: try PTPOperationResponse(
                            payloadBytes: ByteCoding.uint16LE(0x200F) + ByteCoding.uint32LE(0)),
                        data: Data())
                }
                return try sessionNotOpen()
            }

            do {
                _ = try await NativeCameraSession.establish(
                    transport: transport,
                    host: "usb:zr-handshake-tests",
                    cameraName: "Nikon ZR",
                    requestPairing: false
                )
                Issue.record("establish opened a session the camera refused")
            } catch {
                #expect(NativeCameraSessionError.isCameraRecording(error), "\(error)")
            }
            #expect(transport.didClose)
        }
    }

    private final class StageLog: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []

        func append(_ value: String) {
            lock.lock()
            values.append(value)
            lock.unlock()
        }

        var snapshot: [String] {
            lock.lock()
            defer { lock.unlock() }
            return values
        }
    }

    private final class ScriptedUSBTransport: USBEstablishingTransport, @unchecked Sendable {
        let reads = AsyncStream<Void>.makeStream()
        let events = AsyncStream<PTPEvent>.makeStream()
        private lazy var iterator = events.stream.makeAsyncIterator()
        var establishmentDeadline: USBEstablishmentDeadline?
        private(set) var deadlines: [Duration?] = []
        func didEstablish() { establishmentDeadline = nil }
        let kind: CameraTransportKind = .usb
        private(set) var operations: [PTPOperationCode] = []
        private(set) var didClose = false
        private let handler:
            @Sendable (PTPOperationCode, UInt32?) async throws -> PTPIPTransactionResult

        init(
            handler:
                @escaping @Sendable (PTPOperationCode, UInt32?) async throws ->
                PTPIPTransactionResult
        ) {
            self.handler = handler
        }

        func executeTransaction(
            operationCode: PTPOperationCode,
            transactionID: UInt32?,
            parameters: [UInt32],
            dataPhase: PTPDataPhase,
            dataOut: Data?,
            deadline: Duration?
        ) async throws -> PTPIPTransactionResult {
            deadlines.append(deadline)
            operations.append(operationCode)
            return try await handler(operationCode, transactionID)
        }

        func nextEvent() async throws -> PTPEvent {
            reads.continuation.yield(())
            guard let event = await iterator.next() else {
                throw NativeCameraSessionError.connectionClosed
            }
            return event
        }

        func close() {
            didClose = true
            events.continuation.finish()
            reads.continuation.finish()
        }
    }

    private func sessionNotOpen() throws -> PTPIPTransactionResult {
        PTPIPTransactionResult(
            operationResponse: try PTPOperationResponse(
                payloadBytes: ByteCoding.uint16LE(0x2003) + ByteCoding.uint32LE(1)),
            data: Data())
    }

    private func usbOK(data: Data = Data(), transactionID: UInt32 = 1) throws
        -> PTPIPTransactionResult
    {
        let payload =
            ByteCoding.uint16LE(PTPResponseCode.ok.rawValue) + ByteCoding.uint32LE(transactionID)
        return PTPIPTransactionResult(
            operationResponse: try PTPOperationResponse(payloadBytes: payload),
            data: data
        )
    }

    func zrDeviceInfoBytes() -> Data {
        var bytes: [UInt8] = [
            100, 0,
            10, 0, 0, 0,
            100, 0,
        ]
        bytes.append(contentsOf: ptpString(""))
        bytes.append(contentsOf: [0, 0])
        bytes.append(contentsOf: emptyUInt16Array())
        bytes.append(contentsOf: emptyUInt16Array())
        bytes.append(contentsOf: emptyUInt16Array())
        bytes.append(contentsOf: emptyUInt16Array())
        bytes.append(contentsOf: emptyUInt16Array())
        bytes.append(contentsOf: ptpString("Nikon"))
        bytes.append(contentsOf: ptpString("ZR"))
        bytes.append(contentsOf: ptpString("1.0"))
        bytes.append(contentsOf: ptpString("ABC123"))
        return Data(bytes)
    }

    private func ptpString(_ value: String) -> [UInt8] {
        guard !value.isEmpty else { return [0] }
        var bytes = [UInt8(value.utf16.count + 1)]
        for unit in value.utf16 {
            bytes += ByteCoding.uint16LE(unit)
        }
        bytes += [0, 0]
        return bytes
    }

    private func emptyUInt16Array() -> [UInt8] {
        [0, 0, 0, 0]
    }

#endif
