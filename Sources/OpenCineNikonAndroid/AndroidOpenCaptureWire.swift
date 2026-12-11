import Foundation
import OpenCineNikon

/// Primitive JNI encodings of the open capture commands (`NikonNative.sessionStartOpenCapture`,
/// `sessionStopOpenCapture`, `sessionOpenCaptureInfo`). Kotlin decodes them in
/// `SwiftCoreCameraSession`; messages come from the shared `Fixtures/nikon-open-capture.tsv` rules.
public enum AndroidOpenCaptureWire {
    /// No session for the owner.
    public static let noSession: Int64 = -1
    /// The session refused for a local reason (media mode busy).
    public static let busy: Int64 = -2
    /// The body never answered.
    public static let noAnswer: Int64 = -3

    /// Shots in the low 32 bits and seconds above them on success; `noSession`, `busy`,
    /// `noAnswer`, or `-(0x10000 + code)` for a body refusal.
    public static func start(_ run: () throws -> NikonOpenCaptureStart) -> Int64 {
        do {
            let start = try run()
            return Int64(start.seconds) << 32 | Int64(start.shots)
        } catch let refusal as NikonOpenCaptureRefusal {
            guard let code = refusal.rawResponseCode else { return noAnswer }
            return -(0x10000 + Int64(code))
        } catch {
            return busy
        }
    }

    /// 0 stopped or already over; `busy`, `noAnswer`, or the body's raw refusal code.
    public static func stop(_ run: () throws -> Void) -> Int32 {
        do {
            try run()
            return 0
        } catch let refusal as NikonOpenCaptureRefusal {
            return refusal.rawResponseCode.map { Int32($0) } ?? Int32(noAnswer)
        } catch {
            return Int32(busy)
        }
    }

    /// `"<condition> <shots> <seconds>"`, the condition as the body's raw value.
    public static func info(_ info: NikonOpenCaptureInfo) -> String {
        let condition: UInt8 =
            switch info.condition {
            case .off: 0
            case .intervalTimer: 1
            case .focusShift: 2
            case .other(let raw): raw
            }
        return "\(condition) \(info.shots) \(info.seconds)"
    }
}
