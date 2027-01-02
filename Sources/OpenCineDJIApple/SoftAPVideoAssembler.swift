#if canImport(os)
import Foundation
import OpenCineDJI
import OpenCineMedia
import os

/// HEVC reassembly on the UDP queue. Main hops only complete access units (~25 Hz),
/// not every SoftAP datagram.
final class SoftAPVideoAssembler: Sendable {
    /// Complete AUs held for the main actor: 2 s at 25 fps. The old cap of 8
    /// (320 ms) turned an ordinary main-thread hitch into reference loss, and
    /// Pocket only sends the next keyframe when asked.
    static let pendingLimit = 50

    struct Delivery {
        let accessUnits: [[UInt8]]
        let discontinuity: Bool
        let awaitingRandomAccess: Bool

        /// A retained old IRAP can paint, but cannot repair missing references
        /// after it. A current IRAP suffix, conversely, restores those references.
        /// Keep the same ordering for production and decoder integration tests.
        @MainActor
        func deliver(
            onDiscontinuity: () -> Void,
            onAccessUnit: ([UInt8]) -> Void
        ) {
            if discontinuity, !awaitingRandomAccess { onDiscontinuity() }
            for accessUnit in accessUnits { onAccessUnit(accessUnit) }
            if discontinuity, awaitingRandomAccess { onDiscontinuity() }
        }
    }

    struct Snapshot {
        var packets = 0
        var dropped = 0
        var lastPacket: Date?
        var lastAU: Date?
        var accessUnits = 0
    }

    struct Ingest {
        var accessUnit: [UInt8]?
        var firstPacket = false
        var shouldHop = false
        var droppedPending = 0
    }

    private struct Pending: Sendable {
        let bytes: [UInt8]
        let randomAccess: Bool
        let configuration: [UInt8]?

        static func sets(_ bytes: [UInt8]) -> Self {
            Pending(bytes: bytes, randomAccess: false, configuration: bytes)
        }
    }

    private struct State: Sendable {
        var depacketizer = HevcDepacketizer()
        var codec: LiveVideoCodec?
        var packets = 0
        var accessUnits = 0
        var lastPacket: Date?
        var lastAU: Date?
        var loggedFirst = false
        var peerCursor: UInt16 = 0
        var hasVideoSeq = false
        /// Telemetry-seeded group 0 before the first `0x02`. Distinct from
        /// `hasVideoSeq` so later `0x01` cannot rewind after video is seen.
        var hasGroup0 = false
        var pending: [Pending] = []
        var awaitingRandomAccess = false
        var discontinuity = false
        var incompleteSeen = 0
        var hopScheduled = false
        var pendingSince: TimeInterval?
        var pendingPeak = 0
        var pendingDrops = 0
        var previousIncomplete = 0
        var previousSequencing = HevcDepacketizer.Sequencing()
        var maximumDeliveryWait: TimeInterval = 0
        var packetTiming = DeliveryCadence(startedAt: ProcessInfo.processInfo.systemUptime)
        var accessUnitTiming = DeliveryCadence(startedAt: ProcessInfo.processInfo.systemUptime)
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func ingest(_ datagram: [UInt8]) -> Ingest {
        lock.withLock { state in
            let now = ProcessInfo.processInfo.systemUptime
            state.packets += 1
            state.packetTiming.note(at: now)
            state.lastPacket = Date()
            if let seq = DumlTransport.transportSeq(datagram) {
                state.peerCursor = seq
                state.hasVideoSeq = true
                state.hasGroup0 = true
            }
            let first = !state.loggedFirst
            if first { state.loggedFirst = true }
            var completed: [UInt8]?
            var shouldHop = false
            var droppedPending = 0
            var next = state.depacketizer.feed(datagram)
            // One packet that fills a gap can finish two pictures, or drop one and finish the next.
            repeat {
                if state.depacketizer.droppedIncomplete > state.incompleteSeen {
                    // Queued AUs completed before the gap and still decode; one may be
                    // the keyframe that repairs it. Only later dependants are lost.
                    state.incompleteSeen = state.depacketizer.droppedIncomplete
                    state.awaitingRandomAccess = true
                    state.discontinuity = true
                }
                guard let accessUnit = next else { break }
                completed = accessUnit
                let admitted = Self.admit(accessUnit, to: &state, at: now)
                shouldHop = shouldHop || admitted.shouldHop
                droppedPending += admitted.dropped
                next = state.depacketizer.next()
            } while true
            if state.discontinuity, !state.hopScheduled {
                state.hopScheduled = true
                shouldHop = true
            }
            return Ingest(
                accessUnit: completed, firstPacket: first, shouldHop: shouldHop,
                droppedPending: droppedPending)
        }
    }

    private static func admit(_ au: [UInt8], to state: inout State, at now: TimeInterval)
        -> (shouldHop: Bool, dropped: Int)
    {
        var droppedPending = 0
        state.accessUnitTiming.note(at: now)
        let facts = LiveVideo.classify(au, streamCodec: state.codec)
        if let detected = facts.detectedCodec { state.codec = detected }
        state.accessUnits += 1
        state.lastAU = Date()
        if facts.randomAccess { state.awaitingRandomAccess = false }
        // Preserve the wire framing of a pure configuration. Strip dependent VCL only
        // when a mixed unit has to survive a discontinuity as configuration alone.
        let configuration = facts.parameterSets.map { facts.hasPicture ? $0 : au }
        if !state.awaitingRandomAccess {
            state.pending.append(Pending(
                bytes: au, randomAccess: facts.randomAccess, configuration: configuration))
        } else if let configuration {
            state.pending.append(.sets(configuration))
        } else {
            droppedPending += 1
        }
        if state.pendingSince == nil { state.pendingSince = now }
        if state.pending.count > pendingLimit {
            // A standalone IRAP still needs its configuration. Drop earlier dependants.
            let lastIRAP = state.pending.lastIndex { $0.randomAccess }
            var prefix: [UInt8]?
            if let lastIRAP, state.pending[lastIRAP].configuration == nil {
                prefix = state.pending[..<lastIRAP].last { $0.configuration != nil }?.configuration
            }
            if let lastIRAP, state.pending.count - lastIRAP + (prefix == nil ? 0 : 1) <= pendingLimit {
                droppedPending += lastIRAP - (prefix == nil ? 0 : 1)
                state.pending.removeFirst(lastIRAP)
                if let prefix { state.pending.insert(.sets(prefix), at: 0) }
            } else {
                let retained = state.pending.last { $0.randomAccess || $0.configuration != nil }
                droppedPending += state.pending.count - (retained == nil ? 0 : 1)
                state.pending = retained.map { unit in
                    if !unit.randomAccess, let sets = unit.configuration { return [.sets(sets)] }
                    return [unit]
                } ?? []
                state.awaitingRandomAccess = true
            }
            state.discontinuity = true
        }
        state.pendingDrops += droppedPending
        state.pendingPeak = max(state.pendingPeak, state.pending.count)
        guard !state.hopScheduled else { return (false, droppedPending) }
        state.hopScheduled = true
        return (true, droppedPending)
    }

    func takePending() -> [[UInt8]] { takeDelivery().accessUnits }

    func takeDelivery() -> Delivery {
        lock.withLock { state in
            if let pendingSince = state.pendingSince {
                state.maximumDeliveryWait = max(
                    state.maximumDeliveryWait,
                    ProcessInfo.processInfo.systemUptime - pendingSince)
            }
            state.pendingSince = nil
            let aus = state.pending.map(\.bytes)
            let discontinuity = state.discontinuity
            state.discontinuity = false
            state.pending.removeAll(keepingCapacity: true)
            state.hopScheduled = false
            return Delivery(
                accessUnits: aus, discontinuity: discontinuity,
                awaitingRandomAccess: state.awaitingRandomAccess)
        }
    }

    var hasPending: Bool {
        lock.withLock { !$0.pending.isEmpty }
    }

    func takeDeliveryWindow(at now: TimeInterval) -> String {
        lock.withLock { state in
            let video = state.packetTiming.takeWindow(at: now)
            let au = state.accessUnitTiming.takeWindow(at: now)
            let waiting = state.pendingSince.map { max(0, now - $0) } ?? 0
            let wait = max(waiting, state.maximumDeliveryWait)
            let incomplete = state.depacketizer.droppedIncomplete
            let dropped = max(0, incomplete - state.previousIncomplete)
            let summary =
                "codec=\(state.codec.map { $0 == .avc ? "avc" : "hevc" } ?? "none") "
                + "videoHz=\(String(format: "%.1f", video?.hertz ?? 0)) "
                + "videoGapMs=\(Int(video?.maximumGapMilliseconds ?? 0)) "
                + "auHz=\(String(format: "%.1f", au?.hertz ?? 0)) "
                + "auGapMs=\(Int(au?.maximumGapMilliseconds ?? 0)) "
                + "mainWaitMs=\(Int(wait * 1_000)) pendingPeak=\(state.pendingPeak) "
                + "queueDrop=\(state.pendingDrops) incompleteDrop=\(dropped) "
                + state.depacketizer.sequencing.summary(since: state.previousSequencing)
            state.previousIncomplete = incomplete
            state.previousSequencing = state.depacketizer.sequencing
            state.pendingPeak = state.pending.count
            state.pendingDrops = 0
            state.maximumDeliveryWait = 0
            return summary
        }
    }

    var incidentQueue: DjiAppleQueueObservation {
        lock.withLock { state in
            DjiAppleQueueObservation(
                bytes: state.pending.reduce(0) { $0 + $1.bytes.count }, count: state.pending.count,
                ageMilliseconds: state.pendingSince.map {
                    max(0, ProcessInfo.processInfo.systemUptime - $0) * 1_000
                },
                incompleteAccessUnits: state.depacketizer.droppedIncomplete,
                drops: state.pendingDrops)
        }
    }

    func snapshot() -> Snapshot {
        lock.withLock { state in
            Snapshot(
                packets: state.packets,
                dropped: state.depacketizer.droppedIncomplete,
                lastPacket: state.lastPacket,
                lastAU: state.lastAU,
                accessUnits: state.accessUnits
            )
        }
    }

    func peerCursor(fallback: UInt16) -> UInt16 {
        lock.withLock { state in
            DumlTransport.AckWindows.windowCursor(
                stored: state.peerCursor, seen: state.hasGroup0, fallback: fallback)
        }
    }

    /// Seed group 0 from telemetry only before the first `0x02`.
    @discardableResult
    func seedPeerCursorIfNeeded(_ cursor: UInt16) -> Bool {
        lock.withLock { state in
            guard
                DumlTransport.AckWindows.shouldSeedVideoCursorFromTelemetry(
                    hasVideoSeq: state.hasVideoSeq)
            else { return false }
            state.peerCursor = cursor
            state.hasGroup0 = true
            return true
        }
    }

    func reset() {
        lock.withLock { $0 = State() }
    }

    /// First `armLiveVideo` must drop leftover GOP bytes without wiping the
    /// ACK video cursor (that left 40 Hz group0=0 until the next 0x02).
    func resetDepacketizerKeepingCursor() {
        lock.withLock { state in
            let cursor = state.peerCursor
            let has = state.hasVideoSeq
            let group0 = state.hasGroup0
            state = State()
            state.peerCursor = cursor
            state.hasVideoSeq = has
            state.hasGroup0 = group0
        }
    }

    /// Clear receive clocks. Stamping `Date()` looked like a live packet and
    /// reset the feed watchdog to idle, which then rebuilt again at 2s.
    func noteRebuild() {
        lock.withLock {
            $0.lastPacket = nil
            $0.lastAU = nil
            $0.depacketizer.reset()
            $0.pending.removeAll()
            $0.hopScheduled = false
            $0.pendingSince = nil
            $0.previousIncomplete = 0
            $0.previousSequencing = HevcDepacketizer.Sequencing()
            $0.incompleteSeen = 0
            $0.awaitingRandomAccess = false
            $0.discontinuity = false
        }
    }
}

#endif
