#if canImport(Darwin) && canImport(os)
    import Foundation
    import Testing

    @testable import OpenCineNikon

    /// SIMULATED body over the real `NativeCameraSession.startLiveView`: the Nikon MTP spec's
    /// live-view entry order (prohibition read, StartLiveView, DeviceReady, record prohibition).
    @Suite struct NativeLiveViewEntryTests {
        @Test func noStartLiveViewWhileTheBodyProhibitsIt() async throws {
            let transport = EntryTransport(prohibitions: [0x0000_0100])
            let trace = TraceSink()
            let session = try await makeSession(transport, trace: trace)
            await transport.clear()

            await #expect(throws: NikonLiveViewProhibitedError(
                prohibition: NikonLiveViewProhibition(rawValue: 0x100))
            ) {
                try await session.startLiveView()
            }
            #expect(!(await transport.operations).contains(.startLiveView))
            #expect(trace.lines.contains { $0.contains("lvProhib=0x100 result=fail") })
            session.close()
        }

        @Test func aFinishingCaptureDelaysLiveViewUntilItClears() async throws {
            let transport = EntryTransport(prohibitions: [0x0000_8000, 0x0000_8000, 0])
            let session = try await makeSession(transport)
            await transport.clear()

            try await session.startLiveView()
            let operations = await transport.operations
            let start = try #require(operations.firstIndex(of: .startLiveView))
            #expect(operations[..<start].filter { $0 == .getDevicePropValue }.count == 3)
            session.close()
        }

        @Test func aReadinessRefusalEndsTheAttemptAtOnce() async throws {
            let transport = EntryTransport(
                readiness: [.deviceBusy, .notLiveView, .ok])
            let session = try await makeSession(transport)
            await transport.clear()

            await #expect(throws: NativeCameraSessionError.self) {
                try await session.startLiveView()
            }
            #expect((await transport.operations).filter { $0 == .deviceReady }.count == 2)
            session.close()
        }

        @Test func recordProhibitionIsReadOnceLiveViewRunsNotAtConnect() async throws {
            let transport = EntryTransport(movieRecordProhibition: 0x0000_2000)
            let trace = TraceSink()
            let session = try await makeSession(transport, trace: trace)
            #expect(!(await transport.reads).contains(PTPPropertyCode.movieRecProhibitionCondition.rawValue))

            try await session.startLiveView()
            let operations = await transport.operations
            let ready = try #require(operations.lastIndex(of: .deviceReady))
            let reads = await transport.reads
            #expect(reads.last == PTPPropertyCode.movieRecProhibitionCondition.rawValue)
            #expect(operations.lastIndex(of: .getDevicePropValue).map { $0 > ready } == true)
            #expect(session.movieRecordProhibitionWhenLiveViewStarted == 0x2000)
            #expect(trace.lines.contains { $0.contains("recProhib=0x2000 result=ok") })

            // A restart of live view in the same session reads it no more.
            await session.stopLiveView()
            try await session.startLiveView()
            let recordReads = await transport.reads.filter {
                $0 == PTPPropertyCode.movieRecProhibitionCondition.rawValue
            }
            #expect(recordReads.count == 1)
            session.close()
        }

        private func makeSession(
            _ transport: EntryTransport, trace: TraceSink = TraceSink()
        ) async throws -> NativeCameraSession {
            try await NativeCameraSession.establish(
                transport: transport, host: "usb:live-view-entry", cameraName: "ZR",
                requestPairing: false,
                onEstablishmentDiagnostic: { line in trace.append(line) })
        }
    }

    // SAFETY: `stored` is only touched under `lock`.
    private final class TraceSink: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func append(_ line: String) { lock.withLock { stored.append(line) } }
        var lines: [String] { lock.withLock { stored } }
    }

    private actor EntryTransport: CameraTransport {
        nonisolated let kind: CameraTransportKind = .usb
        private var prohibitions: [UInt32]
        private var readiness: [PTPResponseCode]
        private let movieRecordProhibition: UInt32
        private(set) var operations: [PTPOperationCode] = []
        private(set) var reads: [UInt32] = []

        init(
            prohibitions: [UInt32] = [0], readiness: [PTPResponseCode] = [.ok],
            movieRecordProhibition: UInt32 = 0
        ) {
            self.prohibitions = prohibitions
            self.readiness = readiness
            self.movieRecordProhibition = movieRecordProhibition
        }

        func clear() {
            operations = []
            reads = []
        }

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
            case .getDevicePropValue:
                let property = parameters.first ?? 0
                reads.append(property)
                if property == PTPPropertyCode.liveViewProhibitionCondition.rawValue {
                    let value = prohibitions.count > 1 ? prohibitions.removeFirst() : prohibitions[0]
                    data = Data(ByteCoding.uint32LE(value))
                } else if property == PTPPropertyCode.movieRecProhibitionCondition.rawValue {
                    data = Data(ByteCoding.uint32LE(movieRecordProhibition))
                } else {
                    code = .unknown
                }
            case .deviceReady:
                code = readiness.count > 1 ? readiness.removeFirst() : readiness[0]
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
            var bytes: [UInt8] = [100, 0, 10, 0, 0, 0, 100, 0]
            bytes += [0, 0, 0]  // Empty vendor extension string and functional mode.
            bytes += ByteCoding.uint32LE(0)
            for _ in 0..<4 { bytes += ByteCoding.uint32LE(0) }
            for value in ["Nikon", "ZR", "1.0", "LIVE-VIEW-ENTRY"] {
                bytes.append(UInt8(value.utf16.count + 1))
                for unit in value.utf16 { bytes += ByteCoding.uint16LE(unit) }
                bytes += [0, 0]
            }
            return Data(bytes)
        }
    }
#endif
