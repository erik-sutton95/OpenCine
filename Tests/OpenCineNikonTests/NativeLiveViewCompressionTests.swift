#if canImport(Darwin) && canImport(os)
    import Foundation
    import Testing

    @testable import OpenCineNikon

    /// SIMULATED body over the real `NativeCameraSession.configureLiveView`. Nikon MTP spec
    /// (Z50): LiveViewImageCompression accepts only 0, 2 and 4, and answers any other value with
    /// Invalid_DeviceProp_Value (0x201C).
    @Suite struct NativeLiveViewCompressionTests {
        @Test func aRefusedQualityPriorityByteFallsBackToTheSameGrade() async throws {
            let transport = CompressionTransport(refusedCompression: [1, 3, 5])
            let session = try await makeSession(transport)
            await transport.clear()

            await session.configureLiveView(size: 3, compression: 5)

            #expect(
                await transport.writes == [
                    PropertyWrite(property: 0xD1AC, value: 3),
                    PropertyWrite(property: 0xD1BC, value: 5),
                    PropertyWrite(property: 0xD1BC, value: 4),
                ])
            #expect(await transport.compression == 4)
            session.close()
        }

        @Test func aBodyThatAcceptsTheByteIsWrittenOnce() async throws {
            let transport = CompressionTransport(refusedCompression: [])
            let session = try await makeSession(transport)
            await transport.clear()

            await session.configureLiveView(size: 3, compression: 5)

            #expect(await transport.writes.filter { $0.property == 0xD1BC }.count == 1)
            #expect(await transport.compression == 5)
            session.close()
        }

        /// The fallback answers the Z50's enum, nothing else: the frame size is the same on
        /// every body, and a write the camera cannot hear (the link failed) is not a refusal.
        @Test func onlyACompressionRefusalSteps() async throws {
            let refusesSize = CompressionTransport(refusedCompression: [], refusedSize: [3])
            let session = try await makeSession(refusesSize)
            await refusesSize.clear()
            await session.configureLiveView(size: 3, compression: 4)
            #expect(await refusesSize.writes.map(\.value) == [3, 4])
            session.close()

            let failing = CompressionTransport(refusedCompression: [])
            let second = try await makeSession(failing)
            await failing.clear()
            await failing.dropWrites()
            await second.configureLiveView(size: 3, compression: 5)
            #expect(await failing.writes.map(\.value) == [3, 5])
            second.close()
        }

        private func makeSession(_ transport: CompressionTransport) async throws
            -> NativeCameraSession
        {
            try await NativeCameraSession.establish(
                transport: transport, host: "usb:live-view-compression", cameraName: "Z 50",
                requestPairing: false)
        }
    }

    private struct PropertyWrite: Equatable, Sendable {
        let property: UInt32
        let value: UInt8
    }

    private struct LinkDown: Error {}

    private actor CompressionTransport: CameraTransport {
        nonisolated let kind: CameraTransportKind = .usb
        private let refusedCompression: Set<UInt8>
        private let refusedSize: Set<UInt8>
        private var failsWrites = false
        private(set) var writes: [PropertyWrite] = []
        private(set) var compression: UInt8 = 0

        init(refusedCompression: Set<UInt8>, refusedSize: Set<UInt8> = []) {
            self.refusedCompression = refusedCompression
            self.refusedSize = refusedSize
        }

        func clear() { writes = [] }
        /// From here on every property write is lost on the link.
        func dropWrites() { failsWrites = true }

        func executeTransaction(
            operationCode: PTPOperationCode, transactionID: UInt32?, parameters: [UInt32],
            dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?
        ) async throws -> PTPIPTransactionResult {
            var code: UInt16 = PTPResponseCode.ok.rawValue
            var data = Data()
            switch operationCode {
            case .getDeviceInfo:
                data = deviceInfo()
            case .setDevicePropValue:
                let property = parameters.first ?? 0
                let value = dataOut?.first ?? 0
                writes.append(PropertyWrite(property: property, value: value))
                if failsWrites { throw LinkDown() }
                let refused = property == 0xD1BC ? refusedCompression : refusedSize
                if refused.contains(value) {
                    code = 0x201C  // Invalid_DeviceProp_Value
                } else if property == 0xD1BC {
                    compression = value
                }
            case .getDevicePropValue:
                code = PTPResponseCode.unknown.rawValue
            default:
                break
            }
            let payload = ByteCoding.uint16LE(code) + ByteCoding.uint32LE(transactionID ?? 1)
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
            var bytes: [UInt8] = [100, 0, 10, 0, 0, 0, 100, 0]
            bytes += [0, 0, 0]  // Empty vendor extension string and functional mode.
            bytes += ByteCoding.uint32LE(0)
            for _ in 0..<4 { bytes += ByteCoding.uint32LE(0) }
            for value in ["Nikon", "Z 50", "1.0", "LIVE-VIEW-COMPRESSION"] {
                bytes.append(UInt8(value.utf16.count + 1))
                for unit in value.utf16 { bytes += ByteCoding.uint16LE(unit) }
                bytes += [0, 0]
            }
            return Data(bytes)
        }
    }
#endif
