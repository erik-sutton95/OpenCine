#if canImport(Metal)
import Foundation

/// A baker reset, presentation invalidation or source lease change retires model history
/// even if both sources use the same raster. The frame number identifies repeat draws.
struct MonitorModelFrame: Equatable, Sendable {
    struct Source: Equatable, Sendable {
        let epoch: UInt64
        let generation: Int
        let lease: UUID?
    }
    let source: Source
    let id: UInt64
}

/// One native model's asynchronous publication. Restarting retires every earlier completion.
public struct MonitorAsyncFrameState: Sendable {
    public struct Ticket: Equatable, Sendable {
        fileprivate let generation: UInt64
        let id: UInt64
        let frame: MonitorModelFrame?
        public let slot: Int
    }
    public struct Admission: Sendable {
        public let ticket: Ticket?
        public let readyIndex: Int?
        public let failure: String?
    }
    private var generation: UInt64 = 0
    private var nextID: UInt64 = 0
    private var current: Ticket?
    private(set) var ready: Ticket?
    public var readyIndex: Int? { ready?.slot }
    private var readers: [Int: Int] = [:]
    private var failure: String?
    public init() {}

    public mutating func reserve(slot: Int) -> Admission {
        reserve(slot: slot, frame: nil)
    }

    mutating func reserve(frame: MonitorModelFrame, count: Int, preview: Bool = false) -> Admission {
        // A preview reads the input only and never advances the model's history.
        let advances = ready?.frame.map { $0.source == frame.source && $0.id < frame.id } ?? true
        let slot = preview || advances ? (0..<count).first(where: available) : nil
        return reserve(slot: slot, frame: frame)
    }

    private func available(_ slot: Int) -> Bool {
        slot != readyIndex && readers[slot] == nil
    }

    private mutating func reserve(slot: Int?, frame: MonitorModelFrame?) -> Admission {
        let previousFailure = failure
        failure = nil
        var ticket: Ticket?
        if current == nil, previousFailure == nil, let slot, available(slot) {
            nextID &+= 1
            ticket = Ticket(generation: generation, id: nextID, frame: frame, slot: slot)
            current = ticket
        }
        return Admission(ticket: ticket, readyIndex: readyIndex, failure: previousFailure)
    }

    /// The caller may read a published slot after its replacement finishes. Multiple
    /// presentations can independently sample the same completed output.
    mutating func acquireReady(for frame: MonitorModelFrame) -> Ticket? {
        guard let ready, let completed = ready.frame,
            completed.source == frame.source, completed.id <= frame.id else { return nil }
        readers[ready.slot, default: 0] += 1
        return ready
    }

    /// Preview inputs and direct texture passes run in the presentation command itself.
    mutating func presentDirectly(_ ticket: Ticket) {
        precondition(current == ticket)
        current = nil
        readers[ticket.slot, default: 0] += 1
    }

    mutating func release(_ ticket: Ticket) {
        guard ticket.generation == generation, let count = readers[ticket.slot] else { return }
        readers[ticket.slot] = count > 1 ? count - 1 : nil
    }

    mutating func cancel(_ ticket: Ticket) {
        if current == ticket { current = nil }
    }

    @discardableResult
    public mutating func complete(_ ticket: Ticket, failure: String? = nil) -> Bool {
        guard current == ticket, ticket.generation == generation else { return false }
        current = nil
        if let failure { self.failure = failure }
        else { ready = ticket }
        return true
    }

    public mutating func reset() {
        generation &+= 1
        current = nil
        ready = nil
        readers.removeAll()
        failure = nil
    }
}
#endif
