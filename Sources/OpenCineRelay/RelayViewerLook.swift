import Foundation

/// What a viewer of a shared feed grades the picture with. Stored by raw value, so the cases'
/// strings are persisted data: never rename them.
public enum RelayViewerLookChoice: String, CaseIterable, Codable, Equatable, Sendable {
    /// The host's monitoring look: its LUT when the host has one on, no LUT when it is off.
    case followHost
    /// No LUT on this viewer, whatever the host shows.
    case off
    /// This device's own LUT setting (its LUT tool and chosen look), as before the host shared
    /// its look.
    case own

    /// A director or client who joins sees what the operator sees without picking a LUT.
    public static let defaultChoice = RelayViewerLookChoice.followHost

    /// The stored choice, or the default for a missing or unknown value.
    public init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .defaultChoice
    }
}

/// What the connected host can tell a viewer about its look.
public enum RelayHostLookAvailability: Equatable, Sendable {
    /// The host's build predates shared looks (its hello declared too low a revision).
    case unsupported
    /// No host hello yet, or the host shares its look but none has arrived on this connection.
    case pending
    /// The host's look arrived and this viewer can render it.
    case received
    /// The host's look arrived but this viewer cannot render it (a cube it cannot use).
    case unusable
}

/// Where a viewer's grade comes from.
public enum RelayViewerLookSource: Equatable, Sendable {
    /// Apply the host's look (which may be "no LUT").
    case host
    /// Apply no LUT.
    case none
    /// Apply this device's own LUT setting.
    case own
}

/// The resolved grade source plus whether the operator should hear that Follow Host could not
/// be honoured.
public struct RelayViewerLookDecision: Equatable, Sendable {
    public let source: RelayViewerLookSource
    /// True when the viewer chose to follow the host but this host cannot share a look it can
    /// use, so this device's own setting applies instead.
    public let hostLookUnavailable: Bool

    public init(source: RelayViewerLookSource, hostLookUnavailable: Bool) {
        self.source = source
        self.hostLookUnavailable = hostLookUnavailable
    }
}

/// One rule for every viewer shell: Follow Host is the default, Off and this device's own LUT
/// are overrides. Until the host's look is known (or when it can never be), a follower keeps
/// its own setting, which is exactly what viewers showed before hosts shared their look.
public enum RelayViewerLookPolicy {
    /// Classifies this connection's host: `hostRevision` is its hello revision (nil before the
    /// hello), `requiredRevision` the lowest revision that shares a look.
    public static func availability(
        hostRevision: Int?, requiredRevision: Int, hasLook: Bool, lookIsUsable: Bool
    ) -> RelayHostLookAvailability {
        guard let hostRevision else { return .pending }
        guard hostRevision >= requiredRevision else { return .unsupported }
        guard hasLook else { return .pending }
        return lookIsUsable ? .received : .unusable
    }

    public static func decide(
        choice: RelayViewerLookChoice, host: RelayHostLookAvailability
    ) -> RelayViewerLookDecision {
        switch choice {
        case .off: return .init(source: .none, hostLookUnavailable: false)
        case .own: return .init(source: .own, hostLookUnavailable: false)
        case .followHost:
            switch host {
            case .received: return .init(source: .host, hostLookUnavailable: false)
            case .pending: return .init(source: .own, hostLookUnavailable: false)
            case .unsupported, .unusable: return .init(source: .own, hostLookUnavailable: true)
            }
        }
    }
}
