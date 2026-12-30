import Foundation

/// Why a Multiview camera step failed, in the operator's words. Kotlin twin: `MultiviewFailure`.
public enum MultiviewFailure: LocalizedError, Equatable, Sendable {
    case timeout, unavailable, rejected, network, pairingDeferred
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .timeout: "Camera did not respond. Close other camera apps and try again."
        case .unavailable: "Camera is not nearby. Check that it is powered on."
        case .rejected:
            "Camera could not complete this step. Check the Wi-Fi details and try again."
        case .network: "Join the shared Wi-Fi network on this device first."
        case .pairingDeferred: "Camera is not ready to pair again. Please try again."
        case .message(let text): text
        }
    }
}

/// The Multiview pairing reply rule. Kotlin twin: `MultiviewPairing`.
public enum MultiviewPairing {
    /// Exact pairing replies only. A previous network session can answer `00 06` at cleanup: that
    /// is not approval, so it throws `pairingDeferred` and the caller closes the link and retries
    /// before sending an access point command. `00 02` is still waiting; anything else refuses.
    public static func acceptsReply(_ response: Duml.Frame, sequence: UInt16) throws -> Bool {
        guard response.seq == sequence, response.cmdSet == 7, response.cmdId == 0x45,
            response.flags & 128 != 0
        else { return false }
        switch response.payload {
        case [0, 1]: return true
        case [0, 2]: return false
        case [0, 6]: throw MultiviewFailure.pairingDeferred
        default: throw MultiviewFailure.rejected
        }
    }
}

/// How a camera link is opened again after a failure that another try can clear: a pairing the
/// camera deferred (`00 06`), or a Bluetooth link it dropped. One rule for the single-camera
/// connection, Multiview's setup and the return to the camera's own Wi-Fi: three attempts, three
/// seconds apart. Everything else ends at once with its own error. Kotlin twin: `CameraLinkRetry`.
public enum CameraLinkRetry {
    public static let attempts = 3
    public static let pause: Duration = .seconds(3)

    /// Runs `attempt` until it succeeds, fails with an error `retries` turns down, or the attempts
    /// are used. `wait` gets the retry it waits for (1 or 2) and the error before it; a
    /// cancellation it throws ends the run. Runs on the caller's actor, so the closures may touch
    /// its state.
    public static func run<Value>(
        isolation: isolated (any Actor)? = #isolation,
        retries: (any Error) throws -> Bool,
        wait: (_ retry: Int, _ error: any Error) async throws -> Void,
        attempt: () async throws -> Value
    ) async throws -> Value {
        for retry in 1..<attempts {
            do {
                return try await attempt()
            } catch {
                guard try retries(error) else { throw error }
                try await wait(retry, error)
            }
        }
        return try await attempt()
    }

    /// What a tile shows while it waits for `retry`.
    public static func progress(retry: Int, deferred: Bool) -> String {
        (deferred ? "Camera is not ready to pair" : "Camera dropped Bluetooth")
            + " · trying again (\(retry + 1) of \(attempts))"
    }
}

/// The camera's `07/07` Wi-Fi name reply, its identity on the shared network. Kotlin twin:
/// `StationIdentity`.
public enum StationIdentity {
    /// A Pocket just returned to its own access point ignored this query until the `53/10` Wi-Fi
    /// wake that single-camera pairing always sends (Pocket 4 Pro, 2026-09-23). One wake and one
    /// retry; any other failure still stops setup.
    public static func read(
        isolation: isolated (any Actor)? = #isolation,
        next: () -> UInt16,
        exchange: (_ frame: Duml.Frame, _ timeout: TimeInterval) async throws -> Duml.Frame,
        pause: (Duration) async throws -> Void,
        log: (String) -> Void
    ) async throws -> [UInt8] {
        let payload: [UInt8]
        do {
            payload = try await exchange(Commands.getWifiSsid(id: next()), 12).payload
        } catch MultiviewFailure.timeout {
            log("identity reply missing; sending Wi-Fi wake once")
            do {
                _ = try await exchange(Commands.session5310(id: next()), 2)
            } catch is MultiviewFailure {}
            try await pause(.milliseconds(600))
            payload = try await exchange(Commands.getWifiSsid(id: next()), 12).payload
        }
        guard payload.count > 2, payload[0] == 0 else { throw MultiviewFailure.rejected }
        return payload
    }
}

/// One Exit handles the captured post-session `00 06` reply: at most three attempts, waiting
/// between them only after a deferred pairing. Any other failure, cancellation included, ends at
/// once with false; a cancelled return is never reported as success. Kotlin twin:
/// `restoreCameraWiFiWithRetry` (which propagates cancellation instead). Runs on the caller's
/// actor, so the closures may touch its state.
public func restoreCameraWiFiWithRetry(
    isolation: isolated (any Actor)? = #isolation,
    waitBetween: () async -> Void,
    attempt: () async throws -> Bool
) async -> Bool {
    do {
        return try await CameraLinkRetry.run(
            retries: { $0 as? MultiviewFailure == .pairingDeferred },
            wait: { _, _ in await waitBetween() }, attempt: attempt)
    } catch {
        return false
    }
}
