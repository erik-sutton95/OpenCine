import Foundation
import OpenCineCore

/// Captured BLE sequence that moves an Osmo from its own access point onto another network:
/// Video mode, station role, then `07/47` join with bounded retry. Shared by Multiview and
/// the per-camera phone-hotspot setup (#406). Transport-free: the shell supplies the BLE
/// exchange and the LAN probe, so this stays portable.
public struct StationJoin {
    public enum Outcome: Equatable, Sendable {
        /// The camera accepted the join; the shell still finds and verifies it on the LAN.
        case joined
        /// `verifyOnNetwork` already found and verified the camera.
        case verified
    }

    public enum Failure: LocalizedError, Hashable {
        case rejected, unsupportedRole, roleRefused, roleStarting, joinSilent, joinRejected
        case hotspotUnavailable
        /// The camera refused the network, and its known Wi-Fi limits say what to check.
        case refusedNetwork(String)

        public var errorDescription: String? {
            switch self {
            case .rejected:
                "Camera could not complete this step. Check the Wi-Fi details and try again."
            case .unsupportedRole:
                "This camera did not report a supported Wi-Fi mode. Shared Wi-Fi setup is experimental for this model."
            case .roleRefused: "The camera did not accept shared Wi-Fi mode."
            case .roleStarting: "Camera Wi-Fi is still starting. Retry with the camera nearby."
            case .joinSilent: "Camera Wi-Fi did not respond. Retry setup with the camera nearby."
            case .joinRejected:
                "The camera could not join the Wi-Fi. Check the password and that the network is in range. WPA3-only networks refuse some cameras: use WPA2/WPA3 with PMF optional."
            case .hotspotUnavailable:
                "Enable Personal Hotspot and Allow Others to Join, then retry. The hotspot network is not available yet."
            case .refusedNetwork(let text): text
            }
        }
    }

    public typealias Exchange = (Duml.Frame, TimeInterval) async throws -> Duml.Frame

    public var model: CameraModel
    public var ssid: String
    public var password: String
    public var hotspot: Bool
    /// Multiview's bounded path for models without a captured preview profile.
    public var experimental = false
    /// Verify an existing station on the LAN before sending credentials again.
    public var probeExistingStation = false

    public init(model: CameraModel, ssid: String, password: String, hotspot: Bool) {
        self.model = model
        self.ssid = ssid
        self.password = password
        self.hotspot = hotspot
    }

    /// `identity` is the camera's `07/07` reply read before the role change. It is the
    /// only proof that a LAN address is this body, so callers verify with it. Runs on the
    /// caller's actor, so shell closures keep their MainActor state.
    public func run(
        isolation: isolated (any Actor)? = #isolation,
        identity: [UInt8],
        exchange: Exchange,
        send: (Duml.Frame) -> Void,
        next: () -> UInt16,
        status: (String) -> Void,
        hotspotReady: () -> Bool,
        verifyOnNetwork: () async throws -> Bool,
        log: (String) -> Void = { _ in },
        sleep: ((TimeInterval) async throws -> Void)? = nil
    ) async throws -> Outcome {
        // Resolved here, not as a closure-literal default (swiftlang/swift#92017).
        let sleep = sleep ?? { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
        guard identity.count > 2, identity[0] == 0 else { throw Failure.rejected }
        _ = try MulticamCommands.join(ssid: ssid, password: password, seq: 0)
        if MulticamSupport.hasPreview(model) && !experimental {
            status("Selecting Video mode")
            send(MulticamCommands.videoMode(seq: next()))
            try await sleep(2)
        }
        let role = try await exchange(MulticamCommands.wifiWorkMode(seq: next()), 12).payload
        let decision = MulticamStationPolicy.decision(
            reply: role,
            allowMissingQuery: experimental
                || MulticamSupport.acceptsMissingRoleQuery(model, reply: role))
        let missingRoleQuery = decision == .setWithoutReadback
        log(
            "station role \(Duml.hex(role)) experimental=\(experimental) decision=\(decision)")
        if MulticamStationPolicy.isUnrecognizedRole(role) {
            log("station role \(Duml.hex(role)) (unrecognized), trying STA switch")
        }
        if decision == .alreadyStation, probeExistingStation, !hotspot || hotspotReady() {
            status("Finding camera on Wi-Fi")
            do {
                if try await verifyOnNetwork() { return .verified }
            } catch {
                if error is CancellationError || error is StationVerifyFinal { throw error }
                // Station role alone does not mean the camera joined this network.
                log("existing station not found, continuing Wi-Fi setup")
            }
            try Task.checkCancellation()
        }
        if decision != .alreadyStation {
            guard decision != .reject else { throw Failure.unsupportedRole }
            let switched = try await exchange(
                MulticamCommands.stationMode(true, seq: next()), 12
            ).payload
            log("station switch reply \(Duml.hex(switched))")
            guard MulticamStationPolicy.acceptsSetter(switched, missingQuery: missingRoleQuery)
            else { throw Failure.roleRefused }
            // The missing-getter shape has no readback; its join result and LAN identity
            // check remain required.
            if !missingRoleQuery {
                var stationReady = false
                for _ in 0..<6 {
                    let reported = try await exchange(
                        MulticamCommands.wifiWorkMode(seq: next()), 12
                    ).payload
                    if reported == [0, 1] {
                        stationReady = true
                        break
                    }
                    log("station role readback \(Duml.hex(reported))")
                    // The starting role may repeat while the camera switches; anything
                    // else is not a move toward station role.
                    guard reported == [0, 0] || reported == role else { throw Failure.rejected }
                    try await sleep(2)
                }
                guard stationReady else { throw Failure.roleStarting }
            }
        }
        status("Waiting for camera Wi-Fi")
        try await sleep(TimeInterval(MulticamJoinPolicy.prepareSettleSeconds))
        for attempt in 1...MulticamJoinPolicy.maximumAttempts {
            status("Joining Wi-Fi · attempt \(attempt) of \(MulticamJoinPolicy.maximumAttempts)")
            let joined: Duml.Frame
            do {
                joined = try await exchange(
                    MulticamCommands.join(ssid: ssid, password: password, seq: next()),
                    MulticamJoinPolicy.replyTimeoutSeconds)
            } catch {
                if error is CancellationError { throw error }
                log("join reply timeout; checking verified LAN identity")
                // A lost BLE reply is not proof that association failed.
                if !hotspot || hotspotReady() {
                    do {
                        if try await verifyOnNetwork() { return .verified }
                    } catch {
                        // Final: the camera answered but can never join (already a member).
                        if error is CancellationError || error is StationVerifyFinal { throw error }
                    }
                }
                if attempt < MulticamJoinPolicy.maximumAttempts {
                    try await sleep(TimeInterval(MulticamJoinPolicy.retryDelaySeconds))
                    continue
                }
                throw Failure.joinSilent
            }
            // Only the fixed-size result is logged, never the credential request.
            let result = joined.payload.prefix(4).map { String(format: "%02x", $0) }
            log("Wi-Fi join attempt=\(attempt) result=\(result.joined(separator: " "))")
            switch MulticamJoinPolicy.decision(reply: joined.payload, attempt: attempt) {
            case .connected: break
            case .retry:
                status("Retrying Wi-Fi connection")
                try await sleep(TimeInterval(MulticamJoinPolicy.retryDelaySeconds))
                continue
            case .rejected:
                // The phone's own hotspot is set to a band every camera has.
                guard !hotspot, let wifi = model.stationWiFi else { throw Failure.joinRejected }
                throw Failure.refusedNetwork(wifi.joinRefusal(camera: model.name))
            }
            break
        }
        if hotspot {
            // The phone's hotspot bridge may appear only after the camera associates.
            status("Waiting for Personal Hotspot")
            var waited: TimeInterval = 0
            while !hotspotReady() && waited < 15 {
                try await sleep(0.25)
                waited += 0.25
            }
            guard hotspotReady() else { throw Failure.hotspotUnavailable }
        }
        return .joined
    }
}
