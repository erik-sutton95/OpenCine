/// How a Nikon body answered OpenSession (0x1002), shared by the iOS and Android establish paths.
///
/// A body recording a movie refuses OpenSession with Access_Denied (0x200F) until the take ends
/// (Nikon MTP spec (ZR), section 6.2). That answer means "the camera is still rolling", not a
/// failed connect, so the recovery that dialed it waits for the take instead of giving up (#429).
package enum NikonOpenSessionAnswer: Equatable, Sendable {
    /// The session is open, or was already open (ImageCaptureCore opens it over USB).
    case opened
    /// Access_Denied: the body is recording and opens no session until the take ends.
    case recording
    /// Any other refusal.
    case rejected(PTPResponseCode)

    /// Access_Denied on the wire. Matched on the raw value: `PTPResponseCode.accessDenied` names
    /// a different code today, and the refused-notice work (#432) owns that mapping.
    static let accessDeniedWireCode: UInt16 = 0x200F

    package init(_ response: PTPOperationResponse) {
        if response.rawResponseCode == Self.accessDeniedWireCode {
            self = .recording
        } else if response.responseCode == .ok || response.responseCode == .sessionAlreadyOpen {
            self = .opened
        } else {
            self = .rejected(response.responseCode)
        }
    }
}
