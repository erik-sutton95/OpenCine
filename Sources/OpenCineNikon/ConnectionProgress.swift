import Foundation

/// Phased connection lifecycle shown in the startup connection progress sheet.
public enum CameraConnectionPhase: Equatable, Sendable {
    case idle
    case readyToJoin
    case joiningWiFi
    case discovering
    case handshaking
    case pairing
    /// Pairing accepted in-app; the operator must now confirm on the camera body, which then
    /// restarts its access point. Held until discovery sees the camera leave and return.
    case confirmOnCamera
    case preparingLiveView
    case connected
    case failed
}

/// Resolves operator-facing copy for the connection progress sheet.
public enum ConnectionProgressCopy {
    /// Builds the device title shown on the progress card.
    public static func resolveDisplayName(
        rawName: String,
        savedCamera: PTPIPSavedCameraRecord?
    ) -> String {
        if let savedCamera {
            let custom =
                savedCamera.presentation?.customName?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !custom.isEmpty {
                return savedCamera.displayTitle
            }
        }

        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Nikon camera" }
        if trimmed.uppercased().hasPrefix("ZR_") {
            return "Nikon ZR"
        }
        return trimmed
    }

    /// Primary status line for the active connection phase.
    public static func statusTitle(phase: CameraConnectionPhase, isUSB _: Bool) -> String {
        switch phase {
        case .idle:
            return ""
        case .readyToJoin:
            return "Ready to connect"
        case .joiningWiFi:
            return "Connecting…"
        case .discovering:
            return "Searching…"
        case .handshaking:
            return "Connecting…"
        case .pairing:
            return "Pairing…"
        case .confirmOnCamera:
            return "Confirm on camera"
        case .preparingLiveView:
            return "Starting live view…"
        case .connected:
            return "Connected"
        case .failed:
            return "Couldn't connect"
        }
    }

    /// Secondary detail line beneath the status title.
    /// - Parameter path: how this attempt reaches the camera, where it is known. Two of these
    ///   lines describe a NETWORK, and over a cable that is simply the wrong noun — "looking for
    ///   it on your network" and "check your network and try again" both send an operator to go
    ///   and inspect a thing this attempt never touches. `nil` keeps the network wording, which is
    ///   right for every path that has one.
    /// - Parameter pairingCode: the code the camera's pairing challenge carried, where one was
    ///   read. The app accepts the request itself, so the Confirm on the body is the real gate;
    ///   the code on the pairing steps lets the operator check that the request the camera shows
    ///   is this phone's when two phones pair on one set (#444). `nil` or blank keeps the line
    ///   without a code.
    public static func statusDetail(
        phase: CameraConnectionPhase,
        deviceName: String,
        friendlyError: String?,
        path: CameraPath.Kind? = nil,
        pairingCode: String? = nil
    ) -> String {
        let overCable = path == .usbC || path == .hdmiCapture
        let code = pairingCode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch phase {
        case .idle:
            return ""
        case .readyToJoin:
            return "Join \(deviceName)'s Wi‑Fi network to continue."
        case .joiningWiFi:
            return "Tap Join when iOS asks to switch networks."
        case .discovering:
            return overCable
                ? "Looking for \(deviceName) on the cable."
                : "Looking for \(deviceName) on your network."
        case .handshaking:
            return "Establishing a secure link with \(deviceName)."
        case .pairing:
            if !code.isEmpty {
                return "Check that \(deviceName) shows code \(code), then confirm the request there."
            }
            return "Confirm the pairing request on \(deviceName)."
        case .confirmOnCamera:
            if !code.isEmpty {
                return
                    "Check that \(deviceName) shows code \(code), then tap “Confirm” there. It will restart its Wi‑Fi, then this phone reconnects."
            }
            return
                "Tap “Confirm” on \(deviceName). It will restart its Wi‑Fi, then this phone reconnects."
        case .preparingLiveView:
            return "Opening the live monitor for \(deviceName)."
        case .connected:
            return "\(deviceName) is ready."
        case .failed:
            if let friendlyError, !friendlyError.isEmpty {
                return friendlyError
            }
            return overCable
                ? "Check the cable and try again."
                : "Check your network and try again."
        }
    }

    /// Maps the app connection state plus progress flags to a sheet phase.
    ///
    /// `isAwaitingBody` is the body wake (`NikonBodyWake`): the attempt has begun, but no
    /// handshake runs while the app waits for a dozing body to answer, so the sheet shows the
    /// waiting step rather than "Establishing a secure link" for the whole wait (hardware pass
    /// 2026-10-25, 1.11).
    public static func resolvePhase(
        isProgressPresented: Bool,
        explicitPhase: CameraConnectionPhase,
        isEstablishingConnection: Bool,
        isPairing: Bool,
        isPreparingLiveView: Bool,
        isConnected: Bool,
        showsFailure: Bool,
        isAwaitingBody: Bool = false
    ) -> CameraConnectionPhase {
        guard isProgressPresented else { return .idle }
        if showsFailure { return .failed }
        if isAwaitingBody { return .discovering }
        if explicitPhase == .readyToJoin { return .readyToJoin }
        if explicitPhase == .joiningWiFi { return .joiningWiFi }
        if isPreparingLiveView { return .preparingLiveView }
        if isConnected, explicitPhase == .connected { return .connected }
        if isPairing { return .pairing }
        if isEstablishingConnection { return .handshaking }
        if explicitPhase == .discovering { return .discovering }
        return explicitPhase == .idle ? .handshaking : explicitPhase
    }
}
