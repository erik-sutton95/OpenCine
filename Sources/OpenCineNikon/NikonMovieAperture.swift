import Foundation

/// Who sets the movie aperture (MovieFnumber 0xD1A9). The body refuses a host write outside A and
/// M (Access_Denied on ZR, Z9, Z8, Z6III, Zf, Z5II and Z fc) and picks the value itself in P, S
/// and Auto, where it is a readout (Nikon MTP spec (ZR), MovieFnumber). Kotlin twin:
/// `NikonMovieAperture` in the nikon module.
public enum NikonMovieAperture {
    /// Why the aperture control is greyed while the camera owns it.
    public static let cameraOwnedReason = "The camera sets the aperture in this mode."

    /// Whether the exposure program leaves the movie aperture to the camera. A U bank counts as
    /// its saved program. An unread program, or a U bank whose program is unread, is not camera
    /// owned: the control stays open rather than guessing a lock.
    public static func isCameraOwned(exposureMode: String?, userModeProgram: String?) -> Bool {
        guard let mode = exposureMode?.trimmingCharacters(in: .whitespaces), !mode.isEmpty else {
            return false
        }
        let program = mode.hasPrefix("U") ? userModeProgram : mode
        guard let program, !program.isEmpty else { return false }
        return program != "A" && program != "M"
    }
}
