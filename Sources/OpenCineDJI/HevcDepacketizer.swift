import Foundation

/// Reassembles Osmo live video. A DJI marker carries a 16-byte header and the
/// little-endian encoded byte count. A large Nano picture spans several transport
/// groups (byte 16 changes after 63 fragments); only the declared size ends it.
/// Sized frames validate the video transport sequence and emit on their final
/// packet. Older/unsized input retains the group-boundary fallback below.
///
/// Wi-Fi can deliver two datagrams in the wrong order or one of them twice. The camera sends a
/// keyframe only when asked, so treating either as loss froze the picture until one arrived.
/// While a packet inside a picture is missing, the ones after it wait in a small window: the
/// missing packet completes the picture, or `reorderLimit` later packets prove it lost. Nothing
/// waits while packets arrive in order, and no timer is involved.
public struct HevcDepacketizer: Sendable {
    /// Packets that wait for a missing one before it counts as lost: about one picture (50 ms at
    /// 4 Mbps). Every picture that waits depends on the missing packet; only a keyframe does not,
    /// and one is longer than this window.
    static let reorderLimit = 16
    /// Farther from the last packet than this is a new stream or an outage, not reordering.
    private static let reorderSpan = 64

    /// What the packet sequence numbers showed since the last reset. Diagnostics: it tells radio
    /// loss from reordering, which look the same once a picture was dropped.
    public struct Sequencing: Equatable, Sendable {
        /// Missing when the window gave up on them.
        public var lost = 0
        /// Arrived out of order in time to be put back.
        public var reordered = 0
        /// Arrived after the window had given up: part of `lost`, but reordering, not radio loss.
        public var late = 0
        public var duplicate = 0
        /// Jumps too far to count, such as an outage or an encoder restart.
        public var jumps = 0

        public init() {}

        /// The counts since `earlier`, as the diagnostics line shows them.
        public func summary(since earlier: Sequencing = Sequencing()) -> String {
            "pktLost=\(lost - earlier.lost) pktReordered=\(reordered - earlier.reordered) "
                + "pktLate=\(late - earlier.late) pktDup=\(duplicate - earlier.duplicate) "
                + "pktJump=\(jumps - earlier.jumps)"
        }
    }

    private struct Waiting: Sendable {
        let sequence: UInt16
        let packet: [UInt8]
    }

    private static let maxEncodedBytes = 4 * 1024 * 1024
    private var sizedMode = false
    private var expectedSize: Int?
    private var sizedBuffer: [UInt8] = []
    private var lastSizedSequence: UInt16?
    /// Last transport packet consumed, including packets drained after a gap closes.
    /// A buffered packet is not acknowledged merely because it arrived.
    package private(set) var acknowledgedSequence: UInt16?
    /// Packets after a missing one, in sequence order.
    private var waiting: [Waiting] = []
    /// The latest sequence numbers given up on, to tell a late packet from a duplicate.
    private var givenUp: [UInt16] = []
    public private(set) var sequencing = Sequencing()
    private var currentFrame: UInt8?
    private var buffer: [UInt8] = []
    private var lastPosition: Int?
    private var corrupt = false
    /// Frames dropped because a fragment was missing. Diagnostic for the live-view HUD.
    public private(set) var droppedIncomplete = 0

    public init() {}

    /// Discard picture bytes on a live re-arm without starting a new transport epoch.
    package init(keepingCursor cursor: UInt16?) {
        acknowledgedSequence = cursor
    }

    private mutating func acknowledge(_ sequence: UInt16) {
        if let current = acknowledgedSequence,
            !DumlTransport.AckWindows.isForward(candidate: sequence, from: current)
        { return }
        acknowledgedSequence = sequence
    }

    /// Returns a finished (and complete) access unit when its final packet arrives (or a legacy
    /// group ends). A packet that fills a gap can finish more than one: call `next()` until it
    /// returns nil before feeding again. `droppedIncomplete` is current at each return, so a drop
    /// between two pictures is seen between them.
    public mutating func feed(_ payload: [UInt8]) -> [UInt8]? {
        guard payload.count > 20, payload[6] == 0x02 else { return nil }  // video packets only
        let body = payload[20...]
        let marker = body.starts(with: [0, 0, 1, 0xff])
        let nonzeroDeclaration =
            marker && body.count >= 16
            && body.dropFirst(4).prefix(4).contains(where: { $0 != 0 })
        if sizedMode || nonzeroDeclaration {
            if !sizedMode {
                sizedMode = true
                buffer.removeAll(keepingCapacity: false)
            }
            return feedSized(payload)
        }
        let frameNo = payload[16]
        let position = Int(payload[18]) * 2 + Int(payload[17] >> 7)  // fragment index within the frame

        var completed: [UInt8]?
        if let cur = currentFrame, cur != frameNo {
            if !buffer.isEmpty {
                if corrupt {
                    droppedIncomplete += 1
                } else {
                    completed = Hevc.stripDjiMarker(buffer)
                }
            }
            buffer.removeAll(keepingCapacity: true)
            corrupt = false
            lastPosition = nil
        }
        currentFrame = frameNo
        if let last = lastPosition {
            if position == last { return completed }  // UDP dup, do not mark the AU corrupt
            if position < last {
                // Same frameNo after a GOP restart / encoder pause. Closing the
                // leftover AU and starting over beats splicing P-frames onto it.
                if !buffer.isEmpty {
                    if corrupt {
                        droppedIncomplete += 1
                    } else {
                        completed = Hevc.stripDjiMarker(buffer)
                    }
                }
                buffer.removeAll(keepingCapacity: true)
                corrupt = false
            } else if position != last + 1 {
                corrupt = true  // lost / reordered fragment
            }
        }
        lastPosition = position
        if let sequence = DumlTransport.transportSeq(payload) { acknowledge(sequence) }
        if payload.count - 20 <= Self.maxEncodedBytes + 16 - buffer.count {
            buffer.append(contentsOf: payload[20...])
        } else {
            corrupt = true
        }
        return completed
    }

    private static func declaredSize(_ body: ArraySlice<UInt8>) -> Int? {
        guard body.count >= 16, body.starts(with: [0, 0, 1, 0xff]) else { return nil }
        let count = (0..<4).reduce(UInt32(0)) {
            $0 | (UInt32(body[body.startIndex + 4 + $1]) << ($1 * 8))
        }
        guard count > 0, count <= maxEncodedBytes else { return nil }
        return Int(count) + 16
    }

    /// The next access unit the last fed packet completed.
    public mutating func next() -> [UInt8]? { sizedMode ? drain() : nil }

    /// How many packets after `last` a sequence number is (0 the same one, negative behind it);
    /// nil when it is outside the reorder span or off the transport's step of 8.
    private static func packets(from last: UInt16, to sequence: UInt16) -> Int? {
        let distance = Int(Int16(bitPattern: sequence &- last))
        guard distance.isMultiple(of: 8), abs(distance / 8) <= reorderSpan else { return nil }
        return distance / 8
    }

    /// The same from the last consumed packet; the first packet of a stream follows on.
    private func packetsAhead(_ sequence: UInt16) -> Int? {
        guard let lastSizedSequence else { return 1 }
        return Self.packets(from: lastSizedSequence, to: sequence)
    }

    private mutating func feedSized(_ packet: [UInt8]) -> [UInt8]? {
        let sequence = UInt16(packet[4]) | (UInt16(packet[5]) << 8)
        guard let ahead = packetsAhead(sequence) else {
            // A stale packet beyond the reorder window is not a stream restart. A new
            // transport explicitly resets the depacketizer and may start anywhere.
            if let last = lastSizedSequence,
                !DumlTransport.AckWindows.isForward(candidate: sequence, from: last)
            {
                sequencing.duplicate += 1
                return nil
            }
            // Resolve whatever waits before accepting a forward jump.
            waiting.append(Waiting(sequence: sequence, packet: packet))
            return drain()
        }
        if ahead <= 0 {
            if let index = givenUp.firstIndex(of: sequence) {
                givenUp.remove(at: index)
                sequencing.late += 1
            } else {
                sequencing.duplicate += 1
            }
            return nil
        }
        if waiting.isEmpty, ahead == 1 { return append(packet, sequence: sequence) }
        let index = waiting.firstIndex {
            Self.packets(from: sequence, to: $0.sequence).map { $0 >= 0 } ?? true
        }
        if let index {
            guard waiting[index].sequence != sequence else {
                sequencing.duplicate += 1
                return nil
            }
            sequencing.reordered += 1
            waiting.insert(Waiting(sequence: sequence, packet: packet), at: index)
        } else {
            waiting.append(Waiting(sequence: sequence, packet: packet))
        }
        return drain()
    }

    /// Consumes waiting packets while they follow on, stopping at each finished access unit.
    private mutating func drain() -> [UInt8]? {
        while let first = waiting.first {
            let ahead = packetsAhead(first.sequence)
            if ahead != 1 {
                // A picture may start after a hole: nothing open depends on what is missing.
                let starts = expectedSize == nil && Self.startsPicture(first.packet)
                let outage = waiting.last.map { packetsAhead($0.sequence) == nil } ?? false
                guard starts || outage || waiting.count > Self.reorderLimit else { return nil }
                giveUp(before: first.sequence, ahead: ahead)
            }
            waiting.removeFirst()
            if let accessUnit = append(first.packet, sequence: first.sequence) { return accessUnit }
        }
        return nil
    }

    private static func startsPicture(_ packet: [UInt8]) -> Bool {
        packet[20...].starts(with: [0, 0, 1, 0xff])
    }

    /// The packets between the last one and `sequence` are lost, and the open picture with them.
    private mutating func giveUp(before sequence: UInt16, ahead: Int?) {
        if let ahead, let last = lastSizedSequence {
            sequencing.lost += ahead - 1
            givenUp.append(contentsOf: (1..<ahead).map { last &+ UInt16($0 * 8) })
            givenUp.removeFirst(max(0, givenUp.count - Self.reorderSpan))
        } else {
            sequencing.jumps += 1
        }
        if expectedSize != nil { dropPicture() }
    }

    private mutating func dropPicture() {
        droppedIncomplete += 1
        expectedSize = nil
        sizedBuffer.removeAll(keepingCapacity: true)
    }

    /// The next packet in sequence.
    private mutating func append(_ packet: [UInt8], sequence: UInt16) -> [UInt8]? {
        lastSizedSequence = sequence
        acknowledge(sequence)
        let body = packet[20...]
        if Self.startsPicture(packet) {
            if expectedSize != nil { dropPicture() }
            sizedBuffer.removeAll(keepingCapacity: true)
            expectedSize = Self.declaredSize(body)
        }
        guard let expectedSize else { return nil }
        guard body.count <= expectedSize - sizedBuffer.count else {
            dropPicture()
            return nil
        }
        sizedBuffer.append(contentsOf: body)
        guard sizedBuffer.count == expectedSize else { return nil }
        let accessUnit = Array(sizedBuffer.dropFirst(16))
        sizedBuffer.removeAll(keepingCapacity: true)
        self.expectedSize = nil
        return accessUnit
    }

    public mutating func reset() {
        sizedMode = false
        expectedSize = nil
        sizedBuffer.removeAll(keepingCapacity: false)
        lastSizedSequence = nil
        acknowledgedSequence = nil
        waiting.removeAll()
        givenUp.removeAll()
        sequencing = Sequencing()
        currentFrame = nil
        buffer.removeAll(keepingCapacity: true)
        lastPosition = nil
        corrupt = false
        droppedIncomplete = 0
    }
}
