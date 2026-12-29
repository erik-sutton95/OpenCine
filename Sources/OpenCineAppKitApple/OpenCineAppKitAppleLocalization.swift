import Foundation

enum OpenCineAppKitAppleLocalization {
    static func text(_ key: String) -> String {
        Bundle.module.localizedString(forKey: key, value: key, table: nil)
    }
}
