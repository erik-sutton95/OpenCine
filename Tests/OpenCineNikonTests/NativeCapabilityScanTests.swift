#if canImport(Darwin) && canImport(os)
    import Foundation
    import Testing

    @testable import OpenCineNikon

    /// SIMULATED body over the real `NativeCameraSession.capabilityScan`.
    @Suite struct NativeCapabilityScanTests {
        @Test func theScanReadsDeviceInfoListsAndDescriptorsThroughTheSession() async throws {
            let transport = ScanTransport()
            let session = try await NativeCameraSession.establish(
                transport: transport, host: "usb:capability-scan", cameraName: "ZR",
                requestPairing: false)
            await transport.clear()

            let report = await session.capabilityScan(isRecording: false)

            #expect(report.stop == nil)
            #expect(report.model == "ZR")
            #expect(report.vendorProperties == [0xD1BC])
            #expect(report.descriptors.map(\.code) == [0x5001, 0xD1BC])
            let operations = await transport.operations
            #expect(operations.first == .getDeviceInfo)
            #expect(!operations.contains(.setDevicePropValue))
            session.close()
        }

        @Test func noReadGoesOutWhileRecording() async throws {
            let transport = ScanTransport()
            let session = try await NativeCameraSession.establish(
                transport: transport, host: "usb:capability-scan", cameraName: "ZR",
                requestPairing: false)
            await transport.clear()

            let report = await session.capabilityScan(isRecording: true)

            #expect(report.stop == .recording)
            #expect(await transport.operations.isEmpty)
            session.close()
        }
    }

    private actor ScanTransport: CameraTransport {
        nonisolated let kind: CameraTransportKind = .usb
        private(set) var operations: [PTPOperationCode] = []

        func clear() { operations = [] }

        func executeTransaction(
            operationCode: PTPOperationCode, transactionID: UInt32?, parameters: [UInt32],
            dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?
        ) async throws -> PTPIPTransactionResult {
            operations.append(operationCode)
            var code = PTPResponseCode.ok
            var data = Data()
            switch operationCode {
            case .getDeviceInfo:
                data = deviceInfo()
            case .getVendorCodes:
                var bytes = ByteCoding.uint32LE(1) + ByteCoding.uint32LE(0xD1BC)
                if parameters == [0x09] { bytes = ByteCoding.uint32LE(0) }
                data = Data(bytes)
            case .getDevicePropDesc:
                let property = UInt16(parameters.first ?? 0)
                data = Data(
                    ByteCoding.uint16LE(property) + ByteCoding.uint16LE(0x0002)
                        + [0x01, 0x00, 0x02, 0x00])
            case .getDevicePropValue:
                code = .unknown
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
            try await executeTransaction(
                operationCode: operationCode, transactionID: transactionID, parameters: parameters,
                dataPhase: dataPhase, dataOut: dataOut, deadline: deadline)
        }
        func nextEvent() async throws -> PTPEvent {
            throw NativeCameraSessionError.connectionClosed
        }
        nonisolated func close() {}

        private func deviceInfo() -> Data {
            var bytes: [UInt8] = [100, 0] + ByteCoding.uint32LE(10) + [100, 0]
            bytes += [0, 0, 0]  // Empty vendor extension string and functional mode.
            let operations: [UInt16] = [0x1001, 0x1014, 0x9439]
            bytes += ByteCoding.uint32LE(UInt32(operations.count))
            for operation in operations { bytes += ByteCoding.uint16LE(operation) }
            bytes += ByteCoding.uint32LE(0)  // Events.
            bytes += ByteCoding.uint32LE(1) + ByteCoding.uint16LE(0x5001)
            bytes += ByteCoding.uint32LE(0) + ByteCoding.uint32LE(0)
            for value in ["Nikon", "ZR", "1.10", "CAPABILITY-SCAN"] {
                bytes.append(UInt8(value.utf16.count + 1))
                for unit in value.utf16 { bytes += ByteCoding.uint16LE(unit) }
                bytes += [0, 0]
            }
            return Data(bytes)
        }
    }
#endif
