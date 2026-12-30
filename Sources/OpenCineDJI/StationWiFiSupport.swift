import OpenCineCore

/// Which shared networks a camera's Wi-Fi can join, from the maker's specification or a test on
/// that body. 2.4 GHz works on every recorded body.
public struct StationWiFiSupport: Equatable, Sendable {
    /// The 5 GHz channels it can use.
    public var fiveGHzChannels: [ClosedRange<Int>]
    public var sixGHz: Bool
    /// Joins a WPA3-only network; nil when no one tested it.
    public var wpa3: Bool?

    public init(fiveGHzChannels: [ClosedRange<Int>], sixGHz: Bool, wpa3: Bool?) {
        self.fiveGHzChannels = fiveGHzChannels
        self.sixGHz = sixGHz
        self.wpa3 = wpa3
    }

    private var channels: String {
        fiveGHzChannels.map { "\($0.lowerBound) to \($0.upperBound)" }.joined(separator: " and ")
    }

    private var refused: String {
        [sixGHz ? nil : "6 GHz", wpa3 == false ? "WPA3-only" : nil]
            .compactMap { $0 }.joined(separator: " or ")
    }

    private var security: String { wpa3 == false ? " with WPA2" : "" }

    /// Why the camera refused a network, once it did: a refusal does not name its reason.
    public func joinRefusal(camera: String) -> String {
        "\(camera) could not join this Wi-Fi. It needs 2.4 GHz, or 5 GHz on channels \(channels)"
            + "\(security)."
            + (refused.isEmpty ? "" : " It cannot join \(refused) networks.")
            + (wpa3 == nil ? " WPA3-only networks refuse some cameras." : "")
            + " Check the router, the range and the password."
    }

    /// The setup checklist's line for this camera.
    public func note(camera: String) -> CameraNetworkNote {
        CameraNetworkNote(
            title: "\(camera) needs 2.4 GHz\(security)",
            detail: "5 GHz works on channels \(channels) only."
                + (refused.isEmpty ? "" : " It cannot join \(refused) networks."))
    }
}
