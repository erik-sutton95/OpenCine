#if os(iOS)
import Foundation

enum CameraControlsLocalization {
    static func shootingMode(_ label: String) -> String {
        switch label {
        case "Video": String(localized: "shootingMode.video", defaultValue: "Video", bundle: .module)
        case "Photo": String(localized: "shootingMode.photo", defaultValue: "Photo", bundle: .module)
        default: text(label)
        }
    }

    static func text(_ key: String) -> String {
        Bundle.module.localizedString(forKey: key, value: key, table: nil)
    }

    /// Translate at the point of display. The camera and motion services compare the original
    /// notes when clearing a toast, retrying calibration or rolling back a failed edit.
    static func controlNote(_ note: String) -> String {
        let roll = " · roll follows the handle in FPV"
        if note.hasSuffix(roll) {
            return controlNote(String(note.dropLast(roll.count))) + text(roll)
        }
        let level = "Couldn't level: "
        if note.hasPrefix(level), note.hasSuffix("° off") {
            let angle = String(note.dropFirst(level.count).dropLast("° off".count))
            return String(localized: "Couldn't level: \(angle)° off", bundle: .module)
        }
        let translated = text(note)
        guard translated == note else { return translated }
        let permission = "Allow Motion & Fitness for ", settings = " in Settings"
        if note.hasPrefix(permission), note.hasSuffix(settings) {
            let app = String(note.dropFirst(permission.count).dropLast(settings.count))
            return String(localized: "Allow Motion & Fitness for \(app) in Settings", bundle: .module)
        }
        if let split = note.range(of: " caps zoom at ") {
            let size = String(note[..<split.lowerBound]), zoom = String(note[split.upperBound...])
            return String(localized: "\(size) caps zoom at \(zoom)", bundle: .module)
        }
        let stale = " was not sent: the camera state changed. Try again."
        if note.hasSuffix(stale) {
            let setting = text(String(note.dropLast(stale.count)))
            return String(localized: "\(setting) was not sent: the camera state changed. Try again.", bundle: .module)
        }
        if note.hasPrefix("Zoom ") {
            let zoom = note.dropFirst(5), unavailable = ": no command"
            if zoom.hasSuffix(unavailable) {
                let factor = String(zoom.dropLast(unavailable.count))
                return String(localized: "Zoom \(factor): no command", bundle: .module)
            }
            if zoom.first?.isNumber == true {
                return String(localized: "Zoom \(String(zoom))", bundle: .module)
            }
        }
        return note
    }

    static func reconnecting(attempt: Int, maximum: Int) -> String {
        String(localized: "Reconnecting… \(attempt) of \(maximum)", bundle: .module)
    }

    static func editing(_ mode: String) -> String {
        String(localized: "Editing \(mode)", bundle: .module)
    }

    static func showsOrHides(_ mode: String) -> String {
        String(localized: "Shows or hides this on \(mode)", bundle: .module)
    }

    static func deleting(_ count: Int) -> String {
        count == 1 ? text("Deleting 1 item…") : String(localized: "Deleting \(count) items…", bundle: .module)
    }

    static func photoPreview(for filename: String) -> String {
        String(localized: "Photo preview for \(filename)", bundle: .module)
    }

    static func show(_ value: String) -> String {
        String(localized: "Show \(value)", bundle: .module)
    }

    static func controlPermission(for name: String) -> String {
        String(localized: "Allow \(name) to control the camera?", bundle: .module)
    }

    static func controlStatus(canControl: Bool, holder: String) -> String {
        canControl ? text("CONTROL · YOU") : String(localized: "CONTROL · \(holder)", bundle: .module)
    }
}
#endif
