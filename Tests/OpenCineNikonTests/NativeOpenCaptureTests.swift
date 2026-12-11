#if canImport(Darwin) && canImport(os)
    import Foundation
    import Testing

    @testable import OpenCineNikon

    /// SIMULATED: the open capture commands over the real NativeCameraSession, against a scripted
    /// transport. Request codes, parameters and the decoding of each answer are asserted; nothing
    /// here qualifies a camera.
    @MainActor @Suite struct NativeOpenCaptureTests {
        @Test func startSendsTheSortAndReadsShotsFromTheResponse() async throws {
            let transport = Transport(operations: Transport.openCaptureOperations)
            let session = try await makeSession(transport)
            await transport.answer(.initiateOpenCaptureV, code: 0x2001, parameters: [20, 0])
            let start = try await session.startOpenCapture(.focusShift)
            #expect(start == NikonOpenCaptureStart(sort: .focusShift, responseParameters: [20, 0]))
            let call = try #require(await transport.calls.last)
            #expect(call.operation == .initiateOpenCaptureV && call.parameters == [2])
            session.close()
        }

        @Test func aRefusedStartCarriesTheRawCode() async throws {
            let transport = Transport(operations: Transport.openCaptureOperations)
            let session = try await makeSession(transport)
            await transport.answer(.initiateOpenCaptureV, code: 0x200F)
            await #expect(
                throws: NikonOpenCaptureRefusal(rawResponseCode: 0x200F)
            ) {
                _ = try await session.startOpenCapture(.intervalTimer)
            }
            #expect(await transport.calls.last?.parameters == [1])
            session.close()
        }

        @Test func stoppingARunThatAlreadyEndedIsNotAnError() async throws {
            let transport = Transport(operations: Transport.openCaptureOperations)
            let session = try await makeSession(transport)
            await transport.answer(.terminateOpenCaptureV, code: 0x2018)
            try await session.stopOpenCapture()
            await transport.answer(.terminateOpenCaptureV, code: 0x200F)
            await #expect(throws: NikonOpenCaptureRefusal(rawResponseCode: 0x200F)) {
                try await session.stopOpenCapture()
            }
            #expect(await transport.calls.last?.parameters == [])
            session.close()
        }

        @Test func infoReadsTheDatasetOnlyOnABodyWithTheOperations() async throws {
            let transport = Transport(operations: Transport.openCaptureOperations)
            let session = try await makeSession(transport)
            let dataset = Data([0x64, 0, 2, 0, 20, 0, 0, 0, 0, 0, 0, 0])
            await transport.answer(.getOpenCaptureInfo, code: 0x2001, data: dataset)
            let info = await session.openCaptureInfo(.focusShift)
            #expect(info == NikonOpenCaptureInfo(condition: .focusShift, shots: 20, seconds: 0))
            #expect(info?.isRunning(.focusShift) == true)
            let call = try #require(await transport.calls.last)
            #expect(call.operation == .getOpenCaptureInfo && call.parameters == [2])
            #expect(call.phase == .dataIn)
            session.close()

            let older = Transport(operations: [0x9207])
            let olderSession = try await makeSession(older)
            await older.clearCalls()
            #expect(await olderSession.openCaptureInfo(.focusShift) == nil)
            #expect(await older.calls.isEmpty)
            olderSession.close()
        }

        private func makeSession(_ transport: Transport) async throws -> NativeCameraSession {
            try await NativeCameraSession.establish(
                transport: transport, host: "usb:open-capture", cameraName: "ZR",
                requestPairing: false)
        }
    }

    private actor Transport: CameraTransport {
        static let openCaptureOperations: [UInt16] = [0x9207, 0x9445, 0x9446, 0x9447]

        struct Call: Sendable {
            let operation: PTPOperationCode
            let parameters: [UInt32]
            let phase: PTPDataPhase
        }
        struct Answer: Sendable {
            let code: UInt16
            let parameters: [UInt32]
            let data: Data
        }
        nonisolated let kind: CameraTransportKind = .usb
        private let operations: [UInt16]
        private(set) var calls: [Call] = []
        private var answers: [PTPOperationCode: Answer] = [:]

        init(operations: [UInt16]) { self.operations = operations }

        func answer(
            _ operation: PTPOperationCode, code: UInt16, parameters: [UInt32] = [],
            data: Data = Data()
        ) {
            answers[operation] = Answer(code: code, parameters: parameters, data: data)
        }

        func clearCalls() { calls = [] }

        func executeTransaction(
            operationCode: PTPOperationCode, transactionID: UInt32?, parameters: [UInt32],
            dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?
        ) async throws -> PTPIPTransactionResult {
            calls.append(.init(operation: operationCode, parameters: parameters, phase: dataPhase))
            let answer =
                answers[operationCode]
                ?? Answer(
                    code: PTPResponseCode.ok.rawValue, parameters: [],
                    data: operationCode == .getDeviceInfo ? deviceInfo(operations) : Data())
            var payload =
                ByteCoding.uint16LE(answer.code) + ByteCoding.uint32LE(transactionID ?? 1)
            for parameter in answer.parameters { payload += ByteCoding.uint32LE(parameter) }
            return PTPIPTransactionResult(
                operationResponse: try PTPOperationResponse(payloadBytes: payload),
                data: answer.data)
        }

        func executeTransaction(
            operationCode: PTPOperationCode, transactionID: UInt32?, parameters: [UInt32],
            dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?,
            admission: NikonCommandAdmission
        ) async throws -> PTPIPTransactionResult {
            try admission.requireCurrent()
            return try await executeTransaction(
                operationCode: operationCode, transactionID: transactionID, parameters: parameters,
                dataPhase: dataPhase, dataOut: dataOut, deadline: deadline)
        }

        func nextEvent() async throws -> PTPEvent {
            throw NativeCameraSessionError.connectionClosed
        }

        nonisolated func close() {}
    }

    private func deviceInfo(_ operations: [UInt16]) -> Data {
        var bytes: [UInt8] = [100, 0, 10, 0, 0, 0, 100, 0]
        bytes += [0, 0, 0]  // Empty vendor extension string and functional mode.
        bytes += ByteCoding.uint32LE(UInt32(operations.count))
        for operation in operations { bytes += ByteCoding.uint16LE(operation) }
        for _ in 0..<4 { bytes += ByteCoding.uint32LE(0) }
        for value in ["Nikon", "ZR", "1.0", "OPEN-CAPTURE"] {
            bytes.append(UInt8(value.utf16.count + 1))
            for unit in value.utf16 { bytes += ByteCoding.uint16LE(unit) }
            bytes += [0, 0]
        }
        return Data(bytes)
    }
#endif
