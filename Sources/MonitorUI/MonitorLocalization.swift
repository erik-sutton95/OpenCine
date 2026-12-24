import Foundation

package enum MonitorLocalization {
    package static func recordingTally(_ label: String) -> String {
        if label == "REC" {
            return String(localized: "recording.tally.active", defaultValue: "REC", bundle: .module)
        }
        return text(label)
    }

    package static func text(_ key: String) -> String {
        let localized = Bundle.module.localizedString(forKey: key, value: key, table: nil)
        if localized != key { return localized }
        if key.hasPrefix("Grant to ") { return String(format: Bundle.module.localizedString(forKey: "Grant to %@", value: nil, table: nil), String(key.dropFirst(9))) }
        if key.hasPrefix("Decrease ") { return String(format: Bundle.module.localizedString(forKey: "Decrease %@", value: nil, table: nil), String(key.dropFirst(9))) }
        if key.hasPrefix("Increase ") { return String(format: Bundle.module.localizedString(forKey: "Increase %@", value: nil, table: nil), String(key.dropFirst(9))) }
        if key.hasPrefix("Open ") { return String(format: Bundle.module.localizedString(forKey: "Open %@", value: nil, table: nil), String(key.dropFirst(5))) }
        return key
    }
}
