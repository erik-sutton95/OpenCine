import Foundation
import OpenCineCore

/// What the member is lending at handoff. Its control link can change later while the same
/// camera stays on screen. Commands still require the current link's own admission.
package struct LiveViewEndpoint: Equatable {
    package let slot: Int
    let cameraID: UUID
    /// Optional for review fixtures. Never infer a physical identity from the route.
    let provenIdentity: [UInt8]?
    let controlHost: String
    let session: CameraSessionID
    let epoch: ControlEpoch
}

/// One borrow of a camera for presentation. Reopening the same source creates a distinct
/// lease. Only the lender knows how to take it back. A lease never closes a camera link or
/// grants command authority across a repair.
@MainActor
package final class SessionLease<Source>: Identifiable {
    package let source: Source
    private var returnToOwner: (@MainActor (SessionLease) -> Void)?
    var isReleased: Bool { returnToOwner == nil }

    init(_ source: Source, release: @escaping @MainActor (SessionLease) -> Void) {
        self.source = source
        returnToOwner = release
    }

    /// The shell, screen and lender can all observe the same exit. Consume the callback
    /// before calling out, including when returning the monitor triggers another dismissal.
    package func release() {
        let action = returnToOwner
        returnToOwner = nil
        action?(self)
    }
}
