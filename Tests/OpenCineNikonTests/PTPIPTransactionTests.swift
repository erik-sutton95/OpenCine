import Foundation
import Testing

@testable import OpenCineNikon

@Test func transactionCollectorStripsDataPrefixesAndReturnsResponse() throws {
    let collector = PTPIPTransactionCollector()

    let response = try collector.collect(from: [
        PTPIPPacket(
            type: .startData,
            payload: Data([
                0x02, 0x00, 0x00, 0x00,
                0x03, 0x00, 0x00, 0x00,
                0x00, 0x00, 0x00, 0x00,
            ])),
        PTPIPPacket(
            type: .data,
            payload: Data([
                0x02, 0x00, 0x00, 0x00,
                0xAA, 0xBB,
            ])),
        PTPIPPacket(
            type: .endData,
            payload: Data([
                0x02, 0x00, 0x00, 0x00,
                0xCC,
            ])),
        PTPIPPacket(
            type: .operationResponse,
            payload: Data([
                0x01, 0x20,
                0x02, 0x00, 0x00, 0x00,
            ])),
    ])

    #expect(response.operationResponse.responseCode == .ok)
    #expect(response.operationResponse.transactionID == 2)
    #expect(response.data == Data([0xAA, 0xBB, 0xCC]))
}

@Test func transactionCollectorRejectsDataPacketsWithoutTransactionPrefix() {
    let collector = PTPIPTransactionCollector()

    #expect(throws: PTPIPTransactionCollectorError.shortDataPayload(type: .data, actualLength: 3)) {
        _ = try collector.collect(from: [
            PTPIPPacket(type: .data, payload: Data([1, 2, 3]))
        ])
    }
}

@Test func transactionCollectorRejectsUnexpectedPacketType() {
    let collector = PTPIPTransactionCollector()

    #expect(throws: PTPIPTransactionCollectorError.unexpectedPacketType(.event)) {
        _ = try collector.collect(from: [
            PTPIPPacket(type: .event, payload: Data())
        ])
    }
}

@Test func transactionCollectorRequiresOperationResponse() {
    let collector = PTPIPTransactionCollector()

    #expect(throws: PTPIPTransactionCollectorError.missingOperationResponse) {
        _ = try collector.collect(from: [
            PTPIPPacket(type: .startData, payload: Data(repeating: 0, count: 12))
        ])
    }
}

@Test func transactionCollectorRejectsMixedAndIncompleteDataPhases() throws {
    let collector = PTPIPTransactionCollector(
        request: PTPOperationRequest(
            dataPhase: .dataIn, operationCode: .getDeviceInfo, transactionID: 2, parameters: []))
    func start(_ length: UInt64) -> PTPIPPacket {
        PTPIPPacket(
            type: .startData,
            payload: Data(
                PTPDataPayloads.startData(
                    transactionID: 2, totalLength: length)))
    }
    let data = PTPIPPacket(type: .data, payload: Data([2, 0, 0, 0, 0xAA, 0xBB]))
    let end = PTPIPPacket(type: .endData, payload: Data([2, 0, 0, 0, 0xCC]))
    let response = PTPIPPacket(type: .operationResponse, payload: Data([1, 0x20, 2, 0, 0, 0]))
    let stale = PTPIPPacket(type: .operationResponse, payload: Data([1, 0x20, 1, 0, 0, 0]))
    let staleStart = PTPIPPacket(
        type: .startData,
        payload: Data(
            PTPDataPayloads.startData(
                transactionID: 1, totalLength: 0)))
    let staleEnd = PTPIPPacket(type: .endData, payload: Data([1, 0, 0, 0]))
    let cases: [[PTPIPPacket]] = [
        [], [staleStart, staleEnd, stale],
        [data, end], [end], [start(3), start(3), data, end], [start(2), data],
        [start(1), end, end], [start(3), end, data], [start(5), data, end],
        [start(2), data, end], [start(1), end, stale],
        [PTPIPPacket(type: .startData, payload: Data(count: 4)), end],
        [start(1), PTPIPPacket(type: .endData, payload: Data([1, 0, 0, 0, 0xCC]))],
        [start(3), PTPIPPacket(type: .data, payload: Data([1, 0, 0, 0, 0, 0])), end],
    ]
    for packets in cases {
        #expect(throws: (any Error).self) {
            _ = try collector.collect(from: packets + [response])
        }
    }
    // A matched refusal needs no dataset. A stale refusal must not end the next request.
    let refused = PTPIPPacket(type: .operationResponse, payload: Data([0x19, 0x20, 2, 0, 0, 0]))
    #expect(try collector.collect(from: [refused]).operationResponse.responseCode == .deviceBusy)
    #expect(throws: NativeCameraSessionError.self) {
        try collector.collect(from: [
            PTPIPPacket(type: .operationResponse, payload: Data([0x19, 0x20, 1, 0, 0, 0]))
        ])
    }
}
