import Foundation
import OpenCineCameraVocabulary
import OpenCineCore
import OpenCineMedia

/// Exposure compensation on a Nikon body (Kotlin `NikonExposureCompensation`, vectors in
/// `Fixtures/nikon-exposure-compensation.tsv`).
///
/// Photo writes `ExposureBiasCompensation` (0x5010, +5 to -5 EV) and video writes
/// `MovieExposureBiasCompensation` (0xD1AB, +3 to -3 EV). Both are INT16 enumerations of EV x 1000
/// with thirds as 333 and 666 (+1666 is +1.7 EV), and the listed values follow `ExposureEVStep`
/// (0xD056): thirds, halves, or whole steps with thirds compensation (Nikon MTP spec (ZR)). The
/// drum takes the body's own list; the step ladder is only for a body that lists none.
public enum NikonExposureCompensation {
    /// The property each side writes. The ZR refuses 0x5010 in video and 0xD1AB in photo.
    public static func property(photography: Bool) -> PTPPropertyCode {
        photography ? .exposureBiasCompensation : .movieExposureBiasCompensation
    }

    /// The widest value each side lists, in thousandths of a stop.
    public static func limit(photography: Bool) -> Int { photography ? 5000 : 3000 }

    /// The label for a value the body reports, or nil when it is not a third or half step.
    public static func label(raw: Int16) -> String? {
        let value = Int(raw)
        guard abs(value) <= 5000, let stops = stops(thousandths: value) else { return nil }
        return label(stops: stops)
    }

    /// The INT16 value a label writes, or nil when the label is not a step a body lists.
    public static func raw(label: String) -> Int16? {
        guard let stops = stops(label: label), let value = thousandths(stops),
            abs(value) <= 5000
        else { return nil }
        return Int16(value)
    }

    /// The exact value a label names: "+1.7" is 5/3, "−0.5" is -1/2. Nil unless the label is
    /// signed (or 0.0) and its tenth is a third or half step.
    public static func stops(label: String) -> Rational? {
        let text = label.trimmingCharacters(in: .whitespaces)
        if text == "0.0" { return Rational(0) }
        let negative = text.hasPrefix(ExposureCompensation.minusSign) || text.hasPrefix("-")
        guard negative || text.hasPrefix("+") else { return nil }
        let parts = text.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 1, let whole = Int(parts[0]), whole >= 0,
            whole <= 5, let tenth = Int(parts[1])
        else { return nil }
        let magnitude: Rational
        switch tenth {
        case 0: magnitude = Rational(whole)
        case 3: magnitude = Rational(whole * 3 + 1, 3)
        case 5: magnitude = Rational(whole * 2 + 1, 2)
        case 7: magnitude = Rational(whole * 3 + 2, 3)
        default: return nil
        }
        return negative ? Rational(-magnitude.numerator, magnitude.denominator) : magnitude
    }

    /// The readout label for an exact value: one decimal, signed, U+2212 for minus.
    public static func label(stops: Rational) -> String? {
        guard thousandths(stops) != nil else { return nil }
        return ExposureCompensation.label(stops: stops.doubleValue)
    }

    /// The body's listed labels, low to high. A list the body did not give is the step ladder.
    public static func options(
        advertised: [String], evStep: UInt8?, photography: Bool
    ) -> [String] {
        advertised.isEmpty ? ladder(evStep: evStep, photography: photography) : advertised
    }

    /// Every value from the low to the high limit in the body's step: halves for
    /// `ExposureEVStep` 3, thirds otherwise (also for "1 step", which compensates in thirds).
    public static func ladder(evStep: UInt8?, photography: Bool) -> [String] {
        let denominator = evStep == 3 ? 2 : 3
        let whole = limit(photography: photography) / 1000
        return (-whole * denominator...whole * denominator).compactMap {
            label(stops: Rational($0, denominator))
        }
    }

    /// Labels for the values a descriptor lists, low to high; values that are not a step drop.
    public static func labels(advertised raw: [Int16]) -> [String] {
        var seen = Set<Int16>()
        return raw.filter { label(raw: $0) != nil && seen.insert($0).inserted }
            .sorted()
            .compactMap { label(raw: $0) }
    }

    /// Why the EV control is greyed: only in M with manual ISO, where it changes nothing. No body
    /// refuses the write in M, and with Auto ISO the body applies it there. An unknown ISO auto
    /// state keeps it open; a U bank counts as the program saved in it.
    public static func unavailability(
        mode: String?, userModeProgram: String?, isoAutoActive: Bool?
    ) -> ControlUnavailability? {
        let program = NikonExposureProgram.effective(mode: mode, userModeProgram: userModeProgram)
        return program == "M" && isoAutoActive == false ? .noEffectInMode : nil
    }

    private static func stops(thousandths value: Int) -> Rational? {
        let whole = abs(value) / 1000
        let fraction: Rational
        switch abs(value) % 1000 {
        case 0: fraction = Rational(0)
        case 333: fraction = Rational(1, 3)
        case 500: fraction = Rational(1, 2)
        case 666: fraction = Rational(2, 3)
        default: return nil
        }
        let magnitude = Rational(whole * fraction.denominator + fraction.numerator, fraction.denominator)
        return value < 0 ? Rational(-magnitude.numerator, magnitude.denominator) : magnitude
    }

    private static func thousandths(_ stops: Rational) -> Int? {
        let magnitude = abs(stops.numerator)
        let whole = magnitude / stops.denominator
        let remainder = magnitude % stops.denominator
        let fraction: Int
        switch (stops.denominator, remainder) {
        case (1, _): fraction = 0
        case (2, 1): fraction = 500
        case (3, 1): fraction = 333
        case (3, 2): fraction = 666
        default: return nil
        }
        let value = whole * 1000 + fraction
        return stops.numerator < 0 ? -value : value
    }
}
