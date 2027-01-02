#if canImport(os)
import OpenCineDJI
import OpenCineMedia
import XCTest

@testable import OpenCineDJIApple

final class NanoFrameQueueTests: XCTestCase {
    func testQueueAgeIsUnknownWithoutAnOldestPendingItem() {
        let assembler = SoftAPVideoAssembler()
        XCTAssertEqual(assembler.incidentQueue.count, 0)
        XCTAssertEqual(assembler.incidentQueue.bytes, 0)
        XCTAssertNil(assembler.incidentQueue.ageMilliseconds)
        _ = assembler.ingest(packet(0, start + [0x02, 1]))
        _ = assembler.ingest(packet(1, start + [0x02, 2]))
        XCTAssertGreaterThan(assembler.incidentQueue.count, 0)
        XCTAssertNotNil(assembler.incidentQueue.ageMilliseconds)
        XCTAssertGreaterThanOrEqual(assembler.incidentQueue.ageMilliseconds ?? -1, 0)
        _ = assembler.takeDelivery()
        XCTAssertEqual(assembler.incidentQueue.count, 0)
        XCTAssertNil(assembler.incidentQueue.ageMilliseconds)
    }

    func testNewSocketSchedulesFrameDeliveryAfterDiscardedOldHop() {
        let assembler = SoftAPVideoAssembler()
        _ = assembler.ingest(packet(0, start + [0x02, 1]))
        XCTAssertTrue(assembler.ingest(packet(1, start + [0x02, 2])).shouldHop)
        // A new bind has its own queue even while the old main-actor hop is pending.
        let replacement = SoftAPVideoAssembler()
        XCTAssertNil(replacement.snapshot().lastPacket)
        XCTAssertNil(replacement.snapshot().lastAU)
        _ = replacement.ingest(packet(2, start + [0x02, 3]))
        XCTAssertTrue(replacement.ingest(packet(3, start + [0x02, 4])).shouldHop)
        XCTAssertEqual(assembler.takePending(), [[0, 0, 1, 0x02, 1]])
        XCTAssertEqual(replacement.takePending(), [[0, 0, 1, 0x02, 3]])
    }

    func testAllRandomAccessBacklogIsStrictlyBounded() {
        let assembler = SoftAPVideoAssembler()
        let key: [UInt8] = [0, 0, 0, 1, 0x67, 0x11, 0, 0, 0, 1, 0x68, 0x22, 0, 0, 0, 1, 0x65, 0x33]
        for frame in 0...UInt8(SoftAPVideoAssembler.pendingLimit * 3) { _ = assembler.ingest(packet(frame, key)) }
        let delivery = assembler.takeDelivery()
        XCTAssertLessThanOrEqual(delivery.accessUnits.count, SoftAPVideoAssembler.pendingLimit)
        XCTAssertTrue(delivery.discontinuity)
    }

    func testOverflowDoesNotDeliverDependantsOfDroppedReference() {
        let assembler = SoftAPVideoAssembler()
        let key: [UInt8] = [0, 0, 0, 1, 0x67, 0x11, 0, 0, 0, 1, 0x68, 0x22, 0, 0, 0, 1, 0x65, 0x33]
        _ = assembler.ingest(packet(0, key))
        for frame in 1...UInt8(SoftAPVideoAssembler.pendingLimit + 6) { _ = assembler.ingest(packet(frame, start + [0x41, frame])) }
        let delivery = assembler.takeDelivery()
        XCTAssertTrue(delivery.discontinuity)
        XCTAssertEqual(delivery.accessUnits, [Hevc.stripDjiMarker(key)])
        _ = assembler.ingest(packet(UInt8(SoftAPVideoAssembler.pendingLimit + 7), start + [0x41, 7]))
        XCTAssertTrue(assembler.takePending().isEmpty)
        _ = assembler.ingest(packet(UInt8(SoftAPVideoAssembler.pendingLimit + 8), key))
        _ = assembler.ingest(packet(UInt8(SoftAPVideoAssembler.pendingLimit + 9), start + [0x41, 9]))
        XCTAssertEqual(assembler.takePending(), [Hevc.stripDjiMarker(key)])
    }

    func testGapKeepsCompleteFramesQueuedBeforeIt() {
        let assembler = SoftAPVideoAssembler()
        let key: [UInt8] = [0, 0, 0, 1, 0x40, 1, 0, 0, 0, 1, 0x42, 1, 0, 0, 0, 1, 0x26, 1]
        _ = assembler.ingest(packet(0, key))
        _ = assembler.ingest(packet(1, start + [0x02, 1]))
        _ = assembler.ingest(packet(2, start + [0x02, 2]))
        _ = assembler.ingest(packet(2, [0x02, 2], position: 2))  // fragment 1 lost
        _ = assembler.ingest(packet(3, start + [0x02, 3]))  // frame 2 dropped
        let delivery = assembler.takeDelivery()
        XCTAssertEqual(
            delivery.accessUnits, [key, start + [0x02, 1]].map(Hevc.stripDjiMarker),
            "the keyframe and its dependant completed before the gap and still decode")
        XCTAssertTrue(delivery.discontinuity)
        XCTAssertTrue(delivery.awaitingRandomAccess)
    }

    /// One late packet can finish its picture and the next: both reach the decoder, in order.
    func testAPacketThatFillsAGapDeliversEveryPictureItCompletes() {
        let assembler = SoftAPVideoAssembler()
        let key = start + [0x26, 1] + [UInt8](repeating: 0xAA, count: 40)
        let first = start + [0x02, 1]
        let second = start + [0x02, 2]
        _ = assembler.ingest(sized(key, sequence: 80))
        let split = sized(first, sequence: 88)
        _ = assembler.ingest(Array(split.dropLast(2)))
        _ = assembler.ingest(sized(second, sequence: 104))
        XCTAssertEqual(assembler.consumedSequence, 88, "104 is still buffered behind 96")
        XCTAssertEqual(assembler.takePending(), [key])
        _ = assembler.ingest(sequenced(96) + split.suffix(2))
        XCTAssertEqual(assembler.consumedSequence, 104, "Both pictures were consumed")
        let delivery = assembler.takeDelivery()
        XCTAssertEqual(delivery.accessUnits, [first, second])
        XCTAssertFalse(delivery.discontinuity)
    }

    func testVideoACKIgnoresDuplicatesAndReorderingUntilExplicitRestart() {
        let assembler = SoftAPVideoAssembler()
        let picture = start + [0x26, 1]
        _ = assembler.ingest(sequenced(0x7000))
        XCTAssertNil(assembler.consumedSequence, "An empty fragment cannot replace telemetry")
        for seq: UInt16 in [0x1000, 0x1008, 0x1010, 0x1008, 0x1010, 0x0800] {
            _ = assembler.ingest(sized(picture, sequence: seq))
        }
        XCTAssertEqual(assembler.consumedSequence, 0x1010)
        XCTAssertEqual(assembler.takePending().count, 3)
        assembler.resetDepacketizerKeepingCursor()
        _ = assembler.ingest(sized(picture, sequence: 0x1008))
        XCTAssertEqual(assembler.consumedSequence, 0x1010)
        let replacement = SoftAPVideoAssembler()
        _ = replacement.ingest(sized(picture, sequence: 0x0800))
        XCTAssertEqual(replacement.consumedSequence, 0x0800)
    }

    func testVideoACKWrapsToZeroAndIgnoresLatePreWrapPackets() {
        let assembler = SoftAPVideoAssembler()
        for seq: UInt16 in [0xFFF8, 0, 0xFFF8] {
            _ = assembler.ingest(sized(start + [0x26, 1], sequence: seq))
        }
        XCTAssertEqual(assembler.consumedSequence, 0)
        let replacement = SoftAPVideoAssembler()
        XCTAssertNil(replacement.consumedSequence)
        // Legacy unsized fragments still acknowledge only forward progress.
        for (frame, seq): (UInt8, UInt16) in [(1, 0x1000), (2, 0x1008), (1, 0x1000)] {
            var fragment = packet(frame, start + [0x26, 1])
            fragment[4] = UInt8(truncatingIfNeeded: seq)
            fragment[5] = UInt8(seq >> 8)
            _ = replacement.ingest(fragment)
        }
        XCTAssertEqual(replacement.consumedSequence, 0x1008)
    }

    func testDeliveryDiagnosticsTellLossFromReorderingPerWindow() {
        let assembler = SoftAPVideoAssembler()
        let key = start + [0x26, 1]
        let split = sized(key, sequence: 80)
        _ = assembler.ingest(Array(split.dropLast(2)))
        _ = assembler.ingest(sized(key, sequence: 96))
        _ = assembler.ingest(sequenced(88) + split.suffix(2))
        XCTAssertTrue(
            assembler.takeDeliveryWindow(at: 1).hasSuffix(
                "incompleteDrop=0 pktLost=0 pktReordered=1 pktLate=0 pktDup=0 pktJump=0"))
        _ = assembler.ingest(sized(key, sequence: 112))
        XCTAssertEqual(assembler.consumedSequence, 112, "A fresh picture closes the gap")
        XCTAssertTrue(
            assembler.takeDeliveryWindow(at: 2).hasSuffix(
                "incompleteDrop=0 pktLost=1 pktReordered=0 pktLate=0 pktDup=0 pktJump=0"))
        _ = assembler.ingest(sized(key, sequence: 104))
        XCTAssertEqual(assembler.consumedSequence, 112, "A late fragment cannot reopen the gap")
    }

    /// A datagram whose picture declares its size, as the cameras send it.
    private func sized(_ picture: [UInt8], sequence: UInt16) -> [UInt8] {
        sequenced(sequence) + [0, 0, 1, 255, UInt8(picture.count), 0, 0, 0]
            + [UInt8](repeating: 0, count: 8) + picture
    }

    private func sequenced(_ sequence: UInt16) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 20)
        bytes[4] = UInt8(sequence & 255)
        bytes[5] = UInt8(sequence >> 8)
        bytes[6] = 2
        return bytes
    }

    private let start: [UInt8] = [0, 0, 0, 1]

    private func packet(_ frame: UInt8, _ nal: [UInt8], position: Int = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 20)
        bytes[6] = 2
        bytes[16] = frame
        bytes[17] = UInt8((position & 1) << 7)
        bytes[18] = UInt8(position >> 1)
        return bytes + nal
    }

    func testNanoBacklogPreservesParametersAndBoundsPSlices() {
        let assembler = SoftAPVideoAssembler()
        let key: [UInt8] = [0, 0, 0, 1, 0x67, 0x11, 0, 0, 0, 1, 0x68, 0x22, 0, 0, 0, 1, 0x65, 0x33]
        _ = assembler.ingest(packet(0, key))
        for frame in 1...UInt8(SoftAPVideoAssembler.pendingLimit + 3) {
            _ = assembler.ingest(packet(frame, start + [0x41, frame]))
        }
        let pending = assembler.takePending()
        XCTAssertLessThanOrEqual(pending.count, SoftAPVideoAssembler.pendingLimit)
        XCTAssertTrue(
            pending.contains(Hevc.stripDjiMarker(key)),
            "Nano SPS/PPS/IDR must survive an overloaded main queue")
    }

    func testAVCConfigurationAndDependentSlicesCannotReopenALostGOP() {
        let assembler = SoftAPVideoAssembler()
        let sets = start + [0x67, 1] + start + [0x68, 1]
        _ = assembler.ingest(packet(0, sets))
        let last = UInt8(SoftAPVideoAssembler.pendingLimit + 2)
        for frame in 1...last {
            _ = assembler.ingest(packet(frame, start + [0x21, frame]))
        }
        let gated = assembler.takeDelivery()
        XCTAssertTrue(gated.awaitingRandomAccess)
        XCTAssertEqual(gated.accessUnits, [Hevc.stripDjiMarker(sets)])
        _ = assembler.ingest(packet(last + 1, sets + start + [0x41, 1]))
        _ = assembler.ingest(packet(last + 2, start + [0x21, 1]))
        let dependent = assembler.takeDelivery()
        XCTAssertEqual(dependent.accessUnits, [sets])
        XCTAssertTrue(dependent.awaitingRandomAccess)
        let idr = start + [0x65, 1]
        _ = assembler.ingest(packet(last + 3, idr))
        _ = assembler.ingest(packet(last + 4, start + [0x41, 1]))
        let recovered = assembler.takeDelivery()
        XCTAssertEqual(recovered.accessUnits, [Hevc.stripDjiMarker(idr)])
        XCTAssertFalse(recovered.awaitingRandomAccess)
    }

    func testNanoCodecSurvivesQueueDrainForLaterIDR() {
        let assembler = SoftAPVideoAssembler()
        _ = assembler.ingest(packet(0, start + [0x67, 1]))
        _ = assembler.ingest(packet(1, start + [0x41, 1]))
        _ = assembler.takePending()
        let idr: [UInt8] = [0, 0, 0, 1, 0x65, 0x33]
        _ = assembler.ingest(packet(2, idr))
        for frame in 3...UInt8(SoftAPVideoAssembler.pendingLimit + 6) {
            _ = assembler.ingest(packet(frame, start + [0x41, frame]))
        }
        let pending = assembler.takePending()
        XCTAssertLessThanOrEqual(pending.count, SoftAPVideoAssembler.pendingLimit)
        XCTAssertTrue(pending.contains(Hevc.stripDjiMarker(idr)))
    }

    func testPocketBacklogStillProtectsHEVCParameters() {
        let assembler = SoftAPVideoAssembler()
        let key: [UInt8] = [0, 0, 0, 1, 0x40, 1, 0, 0, 0, 1, 0x42, 1, 0, 0, 0, 1, 0x44, 1]
        _ = assembler.ingest(packet(0, key))
        for frame in 1...UInt8(SoftAPVideoAssembler.pendingLimit + 3) {
            _ = assembler.ingest(packet(frame, start + [0x02, frame]))
        }
        let pending = assembler.takePending()
        XCTAssertLessThanOrEqual(pending.count, SoftAPVideoAssembler.pendingLimit)
        XCTAssertTrue(pending.contains(Hevc.stripDjiMarker(key)))
    }
}

#endif
