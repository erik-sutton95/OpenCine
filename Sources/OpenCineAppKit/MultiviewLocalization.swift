import Foundation

package enum OpenCineAppKitLocalization {
    package static func text(_ key: String) -> String {
        Bundle.module.localizedString(forKey: key, value: key, table: nil)
    }

    static func tally(_ value: String) -> String {
        guard value.hasPrefix("REC ") else { return text(value) }
        let duration = String(value.dropFirst(4))
        return String(localized: "REC \(duration)", bundle: .module)
    }

    package static func transferRate(_ label: String?) -> String? {
        label == "Stalled" ? localized("Stalled") : label
    }

    static func progress(_ value: String) -> String {
        let prefix = "Joining Wi-Fi · attempt "
        guard value.hasPrefix(prefix), let range = value.range(of: " of ", range: prefix.endIndex..<value.endIndex) else {
            return text(value)
        }
        let attempt = value[prefix.endIndex..<range.lowerBound]
        let maximum = value[range.upperBound...]
        guard Int(attempt) != nil, Int(maximum) != nil else { return value }
        return String(format: text("Joining Wi-Fi · attempt %@ of %@"), String(attempt), String(maximum))
    }
}
