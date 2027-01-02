import Foundation

/// Result of draining packets for a single PTP operation.
public struct PTPIPTransactionResult: Equatable, Sendable {
    public init(operationResponse: PTPOperationResponse, data: Data) {
        self.operationResponse = operationResponse
        self.data = data
    }

    public let operationResponse: PTPOperationResponse
    public let data: Data
    var timing: PTPCommandTiming?

    // Local scheduling does not change the camera's response.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.operationResponse == rhs.operationResponse && lhs.data == rhs.data
    }
}

struct PTPCommandTiming: Sendable {
    let queueMilliseconds: Double
    let responseMilliseconds: Double

    init(
        queued: ContinuousClock.Instant, sent: ContinuousClock.Instant,
        received: ContinuousClock.Instant
    ) {
        queueMilliseconds = (sent - queued) / .milliseconds(1)
        responseMilliseconds = (received - sent) / .milliseconds(1)
    }
}

/// One per command socket. The socket holds exclusive access from admission through
/// the matching response, and must retire the stream on any error from this exchange.
package struct PTPIPTransactionEngine {
    private var nextID: UInt32 = 1

    package init() {}

    package mutating func execute(
        operationCode: PTPOperationCode, transactionID explicitID: UInt32?,
        parameters: [UInt32], dataPhase: PTPDataPhase, dataOut: Data?,
        send: (PTPIPPacket) throws -> Void, receive: () throws -> PTPIPPacket
    ) throws -> PTPIPTransactionResult {
        let id = explicitID ?? nextID
        let request = PTPOperationRequest(
            dataPhase: dataPhase, operationCode: operationCode, transactionID: id,
            parameters: parameters)
        try send(PTPIPPacket(type: .operationRequest, payload: Data(request.payloadBytes)))
        // A refusal at first send has not consumed a wire ID.
        if explicitID == nil { nextID = nextID == .max ? 1 : nextID + 1 }
        if let dataOut {
            let start = PTPDataPayloads.startData(
                transactionID: id, totalLength: UInt64(dataOut.count))
            try send(PTPIPPacket(type: .startData, payload: Data(start)))
            let end = PTPDataPayloads.endData(transactionID: id, data: dataOut)
            try send(PTPIPPacket(type: .endData, payload: Data(end)))
        }

        var collector = PTPIPTransactionCollector(request: request)
        while true {
            if let result = try collector.consume(receive()) { return result }
        }
    }
}

/// Validates each packet as it arrives, before retaining any payload or reading another packet.
public struct PTPIPTransactionCollector: Sendable {
    private var expectedID: UInt32?
    private var direction: PTPDataPhase = .noDataOrDataIn
    private var declaredLength: UInt64?
    private var ended = false
    private var packetCount = 0
    private var data = Data()

    /// For offline packet sequences without a request, bind to the first packet's ID.
    public init() {}

    /// Both live transports bind to the actual request, including explicit session ID zero.
    public init(request: PTPOperationRequest) {
        expectedID = request.transactionID
        direction = request.dataPhase
    }

    public func collect(from packets: [PTPIPPacket]) throws -> PTPIPTransactionResult {
        var collector = self
        for packet in packets {
            if let result = try collector.consume(packet) { return result }
        }
        throw PTPIPTransactionCollectorError.missingOperationResponse
    }

    private mutating func match(_ id: UInt32) throws {
        if let expectedID, expectedID != id {
            throw NativeCameraSessionError.connectionFailed(
                "PTP-IP transaction ID \(id) did not match request \(expectedID).")
        }
        expectedID = id
    }

    fileprivate mutating func consume(_ packet: PTPIPPacket) throws -> PTPIPTransactionResult? {
        let payload = packet.payload
        if packet.type == .operationResponse {
            guard (6...26).contains(payload.count), (payload.count - 6).isMultiple(of: 4) else {
                throw NativeCameraSessionError.connectionFailed("Invalid PTP-IP response length.")
            }
            let response = try PTPOperationResponse(payloadBytes: Array(payload))
            try match(response.transactionID)
            guard declaredLength == nil || ended,
                direction != .dataIn || response.responseCode != .ok || ended
            else {
                throw NativeCameraSessionError.connectionFailed("Incomplete PTP-IP data phase.")
            }
            return PTPIPTransactionResult(operationResponse: response, data: data)
        }

        packetCount += 1
        guard packetCount <= 512 else {
            throw NativeCameraSessionError.connectionFailed(
                "PTP-IP transaction exceeded 512 packets.")
        }
        switch packet.type {
        case .startData:
            guard direction != .dataOut, declaredLength == nil, payload.count == 12 else {
                throw PTPIPTransactionCollectorError.unexpectedPacketType(.startData)
            }
            let header = Array(payload)
            try match(ByteCoding.readUInt32LE(header, at: 0))
            let length = ByteCoding.readUInt64LE(header, at: 4)
            // Bound the entire buffered transfer, not just each individual packet.
            guard length <= 128 * 1024 * 1024 else {
                throw NativeCameraSessionError.connectionFailed("PTP-IP data phase is too large.")
            }
            declaredLength = length
        case .data, .endData:
            guard payload.count >= 4 else {
                throw PTPIPTransactionCollectorError.shortDataPayload(
                    type: packet.type, actualLength: payload.count)
            }
            guard let declaredLength, !ended else {
                throw PTPIPTransactionCollectorError.unexpectedPacketType(packet.type)
            }
            try match(ByteCoding.readUInt32LE(Array(payload.prefix(4)), at: 0))
            let total = UInt64(data.count + payload.count - 4)
            ended = packet.type == .endData
            guard total <= declaredLength, !ended || total == declaredLength else {
                throw NativeCameraSessionError.connectionFailed("PTP-IP data length mismatch.")
            }
            data.append(payload.dropFirst(4))
        default:
            throw PTPIPTransactionCollectorError.unexpectedPacketType(packet.type)
        }
        return nil
    }
}

/// Errors that can occur while collecting transaction packets.
public enum PTPIPTransactionCollectorError: LocalizedError, Equatable, Sendable {
    /// A data packet payload was shorter than expected.
    case shortDataPayload(type: PTPIPPacketType, actualLength: Int)
    /// An unexpected packet type was encountered.
    case unexpectedPacketType(PTPIPPacketType)
    /// No Operation_Response packet was found.
    case missingOperationResponse

    public var errorDescription: String? {
        switch self {
        case .shortDataPayload(let type, let actualLength):
            "PTP-IP \(type) data payload was too short (\(actualLength) bytes)."
        case .unexpectedPacketType(let type):
            "Unexpected PTP-IP packet type \(type) while collecting a transaction."
        case .missingOperationResponse:
            "Transaction completed without an Operation_Response packet."
        }
    }
}
