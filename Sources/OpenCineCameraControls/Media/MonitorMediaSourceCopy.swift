import Foundation

/// Display copy for a camera that keeps its files on the current connection.
/// The app uses the same catalog as the shared gallery, including its empty state.
public enum MonitorMediaSourceCopy {
    public static func filesHeldNotice(device: String, hidden: Int, computer: Bool = false) -> String {
        let deviceName = localized(device)
        let prefix = String(localized: "Only clips on \(deviceName) are shown.", bundle: .module)
        let reason = hidden > 0
            ? filesOnCamera(hidden, more: true, computer: computer)
            : computer
                ? localized("This camera does not share its clips on this network.")
                : localized("New clips open on the camera’s own Wi-Fi.")
        return prefix + " " + reason
    }

    public static func filesHeldEmptyTitle(device: String, items: String) -> String {
        let category = localized(items), deviceName = localized(device)
        return String(localized: "No \(category) on \(deviceName)", bundle: .module)
    }

    public static func filesHeldEmpty(hidden: Int, computer: Bool = false) -> String {
        filesOnCamera(hidden, more: false, computer: computer)
    }

    public static func filesHeldClip(computer: Bool = false) -> String {
        computer
            ? localized("This clip is still on the camera, which does not share its clips on this network.")
            : localized("This clip is still on the camera. It plays on the camera’s own Wi-Fi.")
    }

    public static var useCameraWiFi: String { localized("Use Camera Wi-Fi") }

    private static func localized(_ key: String) -> String {
        Bundle.module.localizedString(forKey: key, value: key, table: nil)
    }

    private static func filesOnCamera(_ count: Int, more: Bool, computer: Bool) -> String {
        if computer {
            if more {
                return count == 1
                    ? localized("1 more is on the camera, which does not share its clips on this network.")
                    : String(localized: "\(count) more are on the camera, which does not share its clips on this network.", bundle: .module)
            }
            return count == 1
                ? localized("1 is on the camera, which does not share its clips on this network.")
                : String(localized: "\(count) are on the camera, which does not share its clips on this network.", bundle: .module)
        }
        if more {
            return count == 1
                ? localized("1 more is on the camera and opens on its own Wi-Fi.")
                : String(localized: "\(count) more are on the camera and open on its own Wi-Fi.", bundle: .module)
        }
        return count == 1
            ? localized("1 is on the camera and opens on its own Wi-Fi.")
            : String(localized: "\(count) are on the camera and open on its own Wi-Fi.", bundle: .module)
    }
}
