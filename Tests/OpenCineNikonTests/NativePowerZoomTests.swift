#if canImport(Darwin) && canImport(os)
    import Foundation
    import OpenCineCore
    import Testing

    @testable import OpenCineNikon

    /// SIMULATED PZ lens body over the real `NativeCameraSession.powerZoom`.
    @Suite struct NativePowerZoomTests {
        @Test func holdAndReleaseSendStartThenStop() async throws {
            let transport = Transport(powerZoomResponse: .ok)
            let session = try await makeSession(transport)
            await transport.clear()

            try await session.powerZoom(.tele, speed: 2)
            try await session.powerZoom(nil, speed: 2)

            let calls = await transport.calls
            #expect(calls.map(\.operation) == [.powerZoomDrive, .powerZoomDrive])
            #expect(calls.map(\.parameters) == [[1, 2, 7], [0, 1, 7]])
            session.close()
        }

        @Test func aBodyWithoutAPowerZoomLensRefuses() async throws {
            let transport = Transport(powerZoomResponse: .accessDenied)
            let session = try await makeSession(transport)
            await #expect(throws: NativeCameraSessionError.self) {
                try await session.powerZoom(.wide, speed: 0)
            }
            session.close()
        }

        private func makeSession(_ transport: Transport) async throws -> NativeCameraSession {
            try await NativeCameraSession.establish(
                transport: transport, host: "usb:power-zoom", cameraName: "ZR",
                requestPairing: false)
        }
    }

    private actor Transport: CameraTransport {
        nonisolated let kind: CameraTransportKind = .usb
        private let powerZoomResponse: PTPResponseCode
        private(set) var calls: [(operation: PTPOperationCode, parameters: [UInt32])] = []

        init(powerZoomResponse: PTPResponseCode) { self.powerZoomResponse = powerZoomResponse }

        func clear() { calls = [] }

        func executeTransaction(
            operationCode: PTPOperationCode, transactionID: UInt32?, parameters: [UInt32],
            dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?
        ) async throws -> PTPIPTransactionResult {
            try Task.checkCancellation()
            calls.append((operationCode, parameters))
            let code = operationCode == .powerZoomDrive ? powerZoomResponse : .ok
            let payload =
                ByteCoding.uint16LE(code.rawValue) + ByteCoding.uint32LE(transactionID ?? 1)
            return PTPIPTransactionResult(
                operationResponse: try PTPOperationResponse(payloadBytes: payload),
                data: operationCode == .getDeviceInfo ? deviceInfo() : Data())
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

    private func deviceInfo() -> Data {
        var bytes: [UInt8] = [100, 0, 10, 0, 0, 0, 100, 0]
        bytes += [0, 0, 0]  // Empty vendor extension string and functional mode.
        bytes += ByteCoding.uint32LE(0)
        for _ in 0..<4 { bytes += ByteCoding.uint32LE(0) }
        for value in ["Nikon", "ZR", "1.0", "POWER-ZOOM"] {
            bytes.append(UInt8(value.utf16.count + 1))
            for unit in value.utf16 { bytes += ByteCoding.uint16LE(unit) }
            bytes += [0, 0]
        }
        return Data(bytes)
    }
#endif
