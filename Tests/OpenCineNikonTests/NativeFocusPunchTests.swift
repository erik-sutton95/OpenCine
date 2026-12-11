#if canImport(Darwin) && canImport(os)
    import Foundation
    import OpenCineCore
    import Testing

    @testable import OpenCineNikon

    /// SIMULATED body with the camera magnifier on, over the real NativeCameraSession: a tap on the
    /// magnified picture reaches `ChangeAfArea` in whole-frame coordinates, and recording puts the
    /// magnifier back before `StartMovieRecInCard` (Focus Punch, #435).
    @Suite struct NativeFocusPunchTests {
        @Test func aTapOnTheMagnifiedPictureLandsInWholeFrameCoordinates() async throws {
            let transport = PunchTransport(magnified: true)
            let session = try await makeSession(transport)
            let frame = try await session.liveViewFrame(deadline: .seconds(1))
            #expect(frame.zoomWindow?.originX == 2_268)
            try await session.changeAfArea(x: 756, y: 504)
            #expect(await transport.parameters(of: .changeAfArea) == [3_024, 2_016])
            session.close()
        }

        @Test func theWholeFramePassesTapsThrough() async throws {
            let transport = PunchTransport(magnified: false)
            let session = try await makeSession(transport)
            _ = try await session.liveViewFrame(deadline: .seconds(1))
            try await session.changeAfArea(x: 756, y: 504)
            #expect(await transport.parameters(of: .changeAfArea) == [756, 504])
            try await session.startRecording()
            #expect(await transport.zoomAreaWrites.isEmpty)
            session.close()
        }

        @Test func recordingPutsTheMagnifierBackFirstAndRetriesOnce() async throws {
            let transport = PunchTransport(magnified: true, refusedStarts: 1)
            let session = try await makeSession(transport)
            _ = try await session.liveViewFrame(deadline: .seconds(1))
            try await session.startRecording()
            let calls = await transport.calls
            let exit = try #require(calls.firstIndex(of: .setDevicePropValue))
            let start = try #require(calls.firstIndex(of: .startMovieRecInCard))
            #expect(exit < start)
            #expect(calls.filter { $0 == .startMovieRecInCard }.count == 2)
            #expect(await transport.zoomAreaWrites == [Data([0, 0])])
            // The tap after the exit is whole-frame again.
            try await session.changeAfArea(x: 756, y: 504)
            #expect(await transport.parameters(of: .changeAfArea) == [756, 504])
            session.close()
        }

        private func makeSession(_ transport: PunchTransport) async throws -> NativeCameraSession {
            let session = try await NativeCameraSession.establish(
                transport: transport, host: "usb:focus-punch", cameraName: "ZR",
                requestPairing: false)
            await transport.clear()
            return session
        }
    }

    private actor PunchTransport: CameraTransport {
        nonisolated let kind: CameraTransportKind = .usb
        private let magnified: Bool
        private var refusedStarts: Int
        private(set) var calls: [PTPOperationCode] = []
        private var lastParameters: [PTPOperationCode: [UInt32]] = [:]
        private(set) var zoomAreaWrites: [Data] = []

        init(magnified: Bool, refusedStarts: Int = 0) {
            self.magnified = magnified
            self.refusedStarts = refusedStarts
        }

        func clear() { calls = [] }
        func parameters(of operation: PTPOperationCode) -> [UInt32]? { lastParameters[operation] }

        func executeTransaction(
            operationCode: PTPOperationCode, transactionID: UInt32?, parameters: [UInt32],
            dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?
        ) async throws -> PTPIPTransactionResult {
            calls.append(operationCode)
            lastParameters[operationCode] = parameters
            var code = PTPResponseCode.ok
            var data = Data()
            switch operationCode {
            case .getDeviceInfo:
                data = punchDeviceInfo()
            case .getLiveViewImageEx:
                data = liveViewObject(magnified: magnified)
            case .setDevicePropValue
            where parameters == [PTPPropertyCode.liveViewZoomArea.rawValue]:
                zoomAreaWrites.append(dataOut ?? Data())
            case .startMovieRecInCard where refusedStarts > 0:
                refusedStarts -= 1
                code = .deviceBusy
            default:
                break
            }
            let payload =
                ByteCoding.uint16LE(code.rawValue) + ByteCoding.uint32LE(transactionID ?? 1)
            return PTPIPTransactionResult(
                operationResponse: try PTPOperationResponse(payloadBytes: payload), data: data)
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

    /// Whole size 6048 x 4032; magnified, the window is 1512 x 1008 around the centre.
    private func liveViewObject(magnified: Bool) -> Data {
        var bytes = [UInt8](repeating: 0, count: 1_024)
        func writeBE(_ value: UInt16, at offset: Int) {
            bytes[offset] = UInt8(value >> 8)
            bytes[offset + 1] = UInt8(value & 0xFF)
        }
        writeBE(6_048, at: 16)
        writeBE(4_032, at: 18)
        writeBE(magnified ? 1_512 : 6_048, at: 20)
        writeBE(magnified ? 1_008 : 4_032, at: 22)
        writeBE(3_024, at: 24)
        writeBE(2_016, at: 26)
        bytes += [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0x01, count: 64)
        return Data(bytes)
    }

    private func punchDeviceInfo() -> Data {
        var bytes: [UInt8] = [100, 0, 10, 0, 0, 0, 100, 0]
        bytes += [0, 0, 0]  // Empty vendor extension string and functional mode.
        bytes += ByteCoding.uint32LE(0)
        for _ in 0..<4 { bytes += ByteCoding.uint32LE(0) }
        for value in ["Nikon", "ZR", "1.0", "FOCUS-PUNCH"] {
            bytes.append(UInt8(value.utf16.count + 1))
            for unit in value.utf16 { bytes += ByteCoding.uint16LE(unit) }
            bytes += [0, 0]
        }
        return Data(bytes)
    }
#endif
