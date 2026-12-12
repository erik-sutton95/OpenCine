import Foundation
import MonitorPresentation
import OpenCineCore

/// What the phone itself sees of its links to cameras, for the one line on the cameras page
/// (OpenCine #477): a camera on the cable, its Wi-Fi or hotspot, cellular only, Local Network off.
///
/// Values only. Each app reads its own platform and fills what it can see without asking for a
/// permission; what it cannot see keeps its default and the line leaves it out (the Wi-Fi name
/// only where the OS gives it to the app).
public struct PhoneLinks: Equatable, Sendable {
    /// Wi-Fi as the phone sees it.
    public enum WiFi: Equatable, Sendable {
        /// Not on a Wi-Fi network (the radio is off, or nothing joined).
        case off
        /// On a Wi-Fi network; its name when the platform lets the app read it.
        case joined(name: String?)
    }

    /// Cameras the phone sees on its cable without asking for access.
    public var usbCameras: Int
    public var wiFi: WiFi
    /// This phone's own hotspot is on (iOS sees it once a device has joined).
    public var hotspotOn: Bool
    /// A cellular data link is up.
    public var cellular: Bool
    /// The app's Local Network access is off (iOS).
    public var localNetworkOff: Bool

    public init(
        usbCameras: Int = 0, wiFi: WiFi = .off, hotspotOn: Bool = false, cellular: Bool = false,
        localNetworkOff: Bool = false
    ) {
        self.usbCameras = usbCameras
        self.wiFi = wiFi
        self.hotspotOn = hotspotOn
        self.cellular = cellular
        self.localNetworkOff = localNetworkOff
    }

    /// The line: the cable, then the network, then Local Network, joined with " · ". It needs
    /// attention when Local Network is off, or when the phone has no Wi-Fi or hotspot and no
    /// camera on its cable, so a wireless camera cannot be reached from here.
    public var status: CamerasPageStatus {
        var parts: [String] = []
        if usbCameras == 1 {
            parts.append("USB camera attached")
        } else if usbCameras > 1 {
            parts.append("\(usbCameras) USB cameras attached")
        }
        if case .joined(let name) = wiFi {
            let named = name?.trimmingCharacters(in: .whitespaces) ?? ""
            parts.append(named.isEmpty ? localized("On Wi-Fi") : localized("Wi-Fi “\(named)”"))
        }
        if hotspotOn { parts.append("Hotspot on") }
        let offline = wiFi == .off && !hotspotOn
        if offline { parts.append(cellular ? localized("Cellular only") : localized("No Wi-Fi")) }
        if localNetworkOff { parts.append("Local Network off") }
        return CamerasPageStatus(
            text: parts.joined(separator: " · "),
            attention: localNetworkOff || (offline && usbCameras == 0))
    }
}

/// What the phone sees on its cable before any access prompt.
public enum CableSight: Sendable, Equatable, CaseIterable {
    /// A camera is on the cable (Android lists a USB device without asking).
    case camera
    /// Nothing is on the cable.
    case nothing
    /// The platform cannot tell before a prompt. iOS: ImageCaptureCore lists a camera only after
    /// the app has asked for camera control access.
    case unknown
}

/// Badges on the routes a setup guide offers, and the route it opens on (OpenCine #477). Badges
/// are naming only: USB-C is the best link; the phone's hotspot is the suggested wireless one when
/// the phone sees no cable. A camera on the cable opens the guide on USB-C; otherwise the guide
/// keeps its own default (the camera's Wi-Fi, which needs no setup on the camera).
public enum RouteBadges {
    public static func badge(_ kind: RouteKind, cable: CableSight) -> String? {
        switch kind {
        case .usb: localized("Best")
        case .phoneHotspot: cable == .nothing ? localized("Suggested") : nil
        case .cameraAccessPoint, .infrastructureNetwork, .captureDevice: nil
        }
    }

    /// The route a guide opens on: USB-C when a camera is on the cable and the guide offers it.
    public static func preselected(_ kinds: [RouteKind], cable: CableSight) -> RouteKind? {
        cable == .camera && kinds.contains(.usb) ? .usb : nil
    }
}
