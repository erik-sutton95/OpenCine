import OpenCineCameraVocabulary

/// What the exposure program (`ExposureProgramMode` 0x500E) decides on a Nikon body, for the Mode
/// tile, the video MODE chip and the movie ISO tile. Kotlin twin: `NikonExposureProgram`; both
/// read `Fixtures/nikon-exposure-program.tsv`.
///
/// The program decides who owns iris and shutter, so the Mode tile shows in every codec. R3D NE
/// changes ISO, not the program: the body keeps P, A, S, M, Auto and the U banks there (Nikon MTP
/// spec, ZR).
public enum NikonExposureProgram {
    /// The program the body runs: a U1 to U4 bank runs its `UserMode` (0xD0FC) program, and the
    /// spec applies every mode rule to a bank as that program. Nil while a bank has not reported
    /// it, or before the body reports a mode.
    public static func effective(mode: String?, userModeProgram: String?) -> String? {
        guard let mode else { return nil }
        return isUserBank(mode) ? userModeProgram : mode
    }

    /// The video strip's MODE chip: shown once the body reports a codec, hidden in R3D NE, where
    /// the operator sets ISO by hand in every program.
    public static func showsVideoReadout(codec: String) -> Bool {
        let trimmed = codec.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !ISOPickerPolicy.isR3DNECodec(trimmed)
    }

    /// Why the Mode tile is grey, or nil. No body changes its program during a take (ZR, Z9 and
    /// Z8 answer Access_Denied while recording).
    public static func modeUnavailability(isRecording: Bool) -> ControlUnavailability? {
        isRecording ? .lockedWhileRecording : nil
    }

    /// Why the movie ISO tile is grey for this program, or nil. In R3D NE the body refuses Auto ISO
    /// and the movie exposure index, and in Auto it refuses the R3D sensitivity and its base, so
    /// R3D NE in Auto leaves no ISO to set (Nikon MTP spec, ZR).
    public static func isoUnavailability(
        codec: String, mode: String?, userModeProgram: String?
    ) -> ControlUnavailability? {
        guard ISOPickerPolicy.isR3DNECodec(codec),
            effective(mode: mode, userModeProgram: userModeProgram) == autoLabel
        else { return nil }
        return .readOnlyInMode
    }

    /// The Auto program's label (`ExposureProgramMode` 0x8010, `UserMode` 23).
    public static let autoLabel = "Auto"

    private static func isUserBank(_ mode: String) -> Bool {
        mode.count == 2 && mode.hasPrefix("U") && mode.last?.isNumber == true
    }
}
