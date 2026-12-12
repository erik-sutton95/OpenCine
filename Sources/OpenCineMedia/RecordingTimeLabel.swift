import OpenCineCore

/// Recording time keeps the observation's provenance on local and relayed surfaces. Under an hour
/// it reads whole minutes ("47 Min"); from an hour up it reads like the camera body's own display,
/// hours then two-digit minutes ("1h25m"). An estimate is marked "~". Kotlin twin:
/// `RecordingTimeLabel`; both read `Fixtures/recording-time.tsv`.
public enum RecordingTimeLabel {
    public static func label(_ minutes: Int64?, origin: ObservationOrigin) -> String? {
        guard let minutes, minutes >= 0 else { return nil }
        let mark = origin == .estimated ? "~" : ""
        guard minutes >= 60 else { return mark + "\(minutes) Min" }
        let rest = minutes % 60
        return mark + "\(minutes / 60)h" + (rest < 10 ? "0" : "") + "\(rest)m"
    }
}
