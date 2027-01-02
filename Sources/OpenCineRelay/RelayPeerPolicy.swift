import Foundation

/// Captured source admission from its actual native owner, not a guessed observation. Native
/// producers vary here; relay scheduling consumes this one predicate around every suspension.
@MainActor public final class RelayFrameAdmission {
    public let isCurrent: @MainActor @Sendable () -> Bool
    public init(isCurrent: @escaping @MainActor @Sendable () -> Bool) { self.isCurrent = isCurrent }
}

/// Same-meaning join policy for typed deployed codecs. Version and passcode refusal happen
/// before a recognized install can reclaim control or receive protected state/picture bytes.
public enum RelayJoinPolicy {
    public struct Refusal: Equatable, Sendable {
        public let reason: String
        public let passcodeRequired: Bool
        public init(reason: String, passcodeRequired: Bool) {
            self.reason = reason
            self.passcodeRequired = passcodeRequired
        }
    }
    public static func refusal(
        hello: RelayPeerHello, profile: RelayWireProfile,
        requiredPasscode: String, versionMismatchReason: String,
        passcodeReason: String = "This broadcast asks for a passcode.",
        requiresVersionMatch: Bool = true
    ) -> Refusal? {
        if requiresVersionMatch && hello.version != profile.version {
            return Refusal(reason: versionMismatchReason, passcodeRequired: false)
        }
        let required = normalizedPasscode(requiredPasscode)
        if !required.isEmpty && hello.passcode.map(normalizedPasscode) != required {
            return Refusal(reason: passcodeReason, passcodeRequired: true)
        }
        return nil
    }

    /// Both sides of a join compare passcodes without surrounding whitespace: the same trim as the
    /// watcher passcode rule (MonitorPresentation `MonitorWatcherPasscodeRule.normalized`).
    public static func normalizedPasscode(_ code: String) -> String {
        code.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// One peer's delivered reference chain and bounded socket writes. Control traffic has its
/// own lane and cannot borrow or consume video capacity. The SDK adapter confines this value.
public struct RelayPeerDelivery: Equatable, Sendable {
    public enum FrameDecision: Equatable, Sendable {
        case send, unavailable, wrongCodec, saturated, needsKeyframe
    }
    public var authorized: Bool
    public var closing = false
    public var acceptsHEVC = true
    public var needsKeyframe = true
    public var inFlightFrames = 0
    public private(set) var inFlightStates = 0
    public init(authorized: Bool = false) { self.authorized = authorized }

    public mutating func admitFrame(
        isHEVC: Bool, isKeyframe: Bool, depth: Int,
        jpegOnly: Bool = false
    ) -> FrameDecision {
        guard authorized && !closing else { return .unavailable }
        guard !(isHEVC && !acceptsHEVC), !(jpegOnly && acceptsHEVC) else { return .wrongCodec }
        guard inFlightFrames < depth else {
            needsKeyframe = true
            return .saturated
        }
        guard !needsKeyframe || isKeyframe else { return .needsKeyframe }
        needsKeyframe = false
        inFlightFrames += 1
        return .send
    }
    public mutating func completeFrame() { inFlightFrames = max(0, inFlightFrames - 1) }
    public func readyForFrame(depth: Int) -> Bool {
        authorized && !closing && inFlightFrames < depth
    }
    public mutating func admitState(maximumInFlight: Int = 1) -> Bool {
        guard authorized && !closing && inFlightStates < maximumInFlight else { return false }
        inFlightStates += 1
        return true
    }
    public mutating func completeState() { inFlightStates = max(0, inFlightStates - 1) }
}

/// A real start/stop or producer replacement changes the token, including ABA reentry. Tokens
/// are never synthesized from a camera name, address or a frame's metadata.
public struct RelayConnectionLifetime: Sendable {
    public private(set) var token = UUID()
    public private(set) var active = false
    public init() {}
    @discardableResult public mutating func begin() -> UUID {
        token = UUID()
        active = true
        return token
    }
    public mutating func retire() {
        token = UUID()
        active = false
    }
    public func admits(_ token: UUID) -> Bool { active && self.token == token }
}

/// Host control and its reconnect window. Source/peer/lease identity is captured before a
/// callback leaves the owner and rechecked at dispatch, so late work cannot command a successor.
public struct RelayHostControl: Sendable {
    public struct Admission: Hashable, Sendable {
        public let source: UUID
        public let peer: UUID
        public let revision: UInt64
    }
    /// A displayed request identifies this exact occurrence, including a repeat from one peer.
    public struct PendingRequest: Hashable, Sendable {
        public let source: UUID
        public let peer: UUID
        public let requestRevision: UInt64
    }
    private struct Peer: Sendable {
        var name: String
        var watcherID: String?
        var authorized: Bool
    }
    public private(set) var source = UUID()
    public private(set) var revision: UInt64 = 0
    public private(set) var requestRevision: UInt64 = 0
    // A prompt can coexist with either a holder or a parked claim. It never grants authority.
    private enum Authority: Sendable {
        case local
        case held(UUID)
        case parked(name: String, lease: RelayParkedControlLease)
    }
    private var authority = Authority.local
    private let windowSeconds: TimeInterval
    private var peers: [UUID: Peer] = [:]
    public private(set) var pendingRequest: PendingRequest?

    public var holder: UUID? {
        guard case .held(let id) = authority else { return nil }
        return id
    }
    public var holderName: String? {
        switch authority {
        case .local: nil
        case .held(let id): peers[id]?.name
        case .parked(let name, _): name
        }
    }
    public var pending: UUID? { pendingRequest?.peer }
    public var pendingName: String? { pending.flatMap { peers[$0]?.name } }
    public var pendingRequestRevision: UInt64? { pendingRequest?.requestRevision }
    public func admits(_ request: PendingRequest) -> Bool {
        pendingRequest == request && peers[request.peer]?.authorized == true
    }
    public var holderWatcherID: String? { holder.flatMap { peers[$0]?.watcherID } }
    public var pendingWatcherID: String? { pending.flatMap { peers[$0]?.watcherID } }

    public init(windowSeconds: TimeInterval = RelayParkedControlLease.defaultWindowSeconds) {
        self.windowSeconds = windowSeconds
    }
    private mutating func transition(to next: Authority) {
        authority = next
        revision &+= 1
    }
    public mutating func resetSource() {
        source = UUID()
        peers.removeAll()
        reclaim()
    }
    public mutating func register(_ id: UUID, name: String, authorized: Bool) {
        // Registration starts a new peer lifetime, even when a host reuses an identifier.
        if holder == id { reclaim() }
        if pending == id { pendingRequest = nil }
        peers[id] = Peer(name: name, watcherID: nil, authorized: authorized)
    }
    @discardableResult public mutating func introduce(
        _ id: UUID, hello: RelayPeerHello,
        authorized: Bool, now: Date
    ) -> Bool {
        guard peers[id] != nil else { return false }
        peers[id] = Peer(name: hello.hostName, watcherID: hello.watcherID, authorized: authorized)
        guard authorized else {
            if pending == id { pendingRequest = nil }
            if holder == id { reclaim() }
            return false
        }
        guard case .parked(_, let lease) = authority, let watcherID = hello.watcherID,
            lease.parkedWatcherID(at: now) == watcherID else { return false }
        transition(to: .held(id))
        return true
    }
    @discardableResult public mutating func request(_ id: UUID, allowsControl: Bool) -> Bool {
        guard allowsControl, peers[id]?.authorized == true else { return false }
        requestRevision &+= 1
        pendingRequest = PendingRequest(source: source, peer: id, requestRevision: requestRevision)
        return true
    }
    @discardableResult public mutating func grantPending() -> Bool {
        guard let pendingRequest else { return false }
        return grantPending(pendingRequest)
    }
    @discardableResult public mutating func grantPending(_ request: PendingRequest) -> Bool {
        guard admits(request) else { return false }
        pendingRequest = nil
        transition(to: .held(request.peer))
        return true
    }
    public mutating func declinePending() {
        if let pendingRequest { declinePending(pendingRequest) }
    }
    @discardableResult public mutating func declinePending(_ request: PendingRequest) -> Bool {
        guard admits(request) else { return false }
        pendingRequest = nil
        return true
    }
    public mutating func reclaim() {
        pendingRequest = nil
        transition(to: .local)
    }
    /// Returns a revision for the scheduled expiry, or nil when there is no parked claim.
    public mutating func drop(_ id: UUID, now: Date) -> UInt64? {
        guard let departing = peers.removeValue(forKey: id) else { return nil }
        if pending == id { pendingRequest = nil }
        guard holder == id else { return nil }
        var lease = RelayParkedControlLease(windowSeconds: windowSeconds)
        guard departing.authorized, lease.park(watcherID: departing.watcherID, now: now) else {
            transition(to: .local)
            return nil
        }
        transition(to: .parked(name: departing.name, lease: lease))
        return revision
    }
    @discardableResult public mutating func expire(expected: UInt64, now: Date) -> Bool {
        guard expected == revision, case .parked(_, let lease) = authority, !lease.isParked(at: now)
        else { return false }
        reclaim()
        return true
    }
    public func admission(for id: UUID) -> Admission? {
        guard peers[id]?.authorized == true, holder == id else { return nil }
        return Admission(source: source, peer: id, revision: revision)
    }
    public func admits(_ value: Admission) -> Bool {
        source == value.source && revision == value.revision && admission(for: value.peer) == value
    }
}
