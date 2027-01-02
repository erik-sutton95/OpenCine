import Darwin
import Foundation
import OpenCineCore
import NetworkExtension

/// Qualification limit (STATE-01): one joined camera access point (192.168.42.x) per phone, so
/// these addresses are process-wide. Sessions own everything else; two simultaneous Luna
/// connections stay unsupported until this is lifted and qualified on hardware.
@MainActor
enum LunaWiFi {
    static var localAddress: String? {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
        defer { freeifaddrs(first) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr else { continue }
            if addr.pointee.sa_family == UInt8(AF_INET) {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0,
                    NI_NUMERICHOST) == 0
                {
                    let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    if text.hasPrefix("192.168.42."), text != "192.168.42.1" {
                        return text
                    }
                }
            }
        }
        return nil
    }

    /// `apply` is the backend's scoped hotspot owner; nil keeps the original direct call.
    /// `prompt` is pending from the system request until iOS answers it.
    static func join(
        _ credentials: LunaStoredWiFi, joinOnce: Bool = false, logPrefix: String,
        apply: (@MainActor (CameraHotspotConfiguration) async throws -> Void)? = nil,
        prompt: LunaJoinPrompt? = nil, reachable: (@MainActor () -> Void)? = nil
    ) async throws {
        try Task.checkCancellation()
        #if targetEnvironment(macCatalyst) || os(macOS)
            guard localAddress != nil else {
                throw ConnectionFailure.luna(
                    .joinFailed, "wifi.join-manually",
                    "Join the camera Wi-Fi in macOS Wi-Fi settings, then reconnect. Its password has been read securely from the camera.",
                    phase: .joiningNetwork)
            }
        #elseif targetEnvironment(simulator)
            guard localAddress != nil else {
                throw ConnectionFailure.luna(
                    .joinFailed, "wifi.join-on-host",
                    "Join the camera Wi-Fi on the Mac to test the live feed in Simulator. Bluetooth pairing requires a physical device.",
                    phase: .joiningNetwork)
            }
        #else
            // Until iOS answers this request its Join alert may be up; `prompt` holds the
            // attempt's timeout meanwhile (not the address wait below).
            do {
                prompt?.begin()
                defer { prompt?.end() }
                if let apply {
                    do {
                        try await apply(.init(selection: .ssid(credentials.ssid),
                            security: .personal(passphrase: credentials.password), joinOnce: joinOnce))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        if let failure = applyFailure(
                            error, network: credentials.ssid, logPrefix: logPrefix)
                        { throw failure }
                    }
                } else {
                    let config = NEHotspotConfiguration(
                        ssid: credentials.ssid, passphrase: credentials.password, isWEP: false)
                    config.joinOnce = joinOnce
                    try await withCheckedThrowingContinuation {
                        (continuation: CheckedContinuation<Void, Error>) in
                        NEHotspotConfigurationManager.shared.apply(config) { error in
                            if let error, let failure = applyFailure(
                                error, network: credentials.ssid, logPrefix: logPrefix)
                            {
                                continuation.resume(throwing: failure)
                            } else {
                                continuation.resume()
                            }
                        }
                    }
                }
            }
        #endif
        let deadline = Date().addingTimeInterval(18)
        while localAddress == nil, Date() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(200))
        }
        guard localAddress != nil else {
            throw ConnectionFailure.luna(
                .joinFailed, "wifi.no-address",
                "The camera Wi-Fi did not assign an address. Reconnect and accept the Wi-Fi join prompt.",
                phase: .joiningNetwork)
        }
        reachable?()
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    /// "Already associated" is success; any other refusal uses the shared copy and actions.
    private nonisolated static func applyFailure(
        _ error: Error, network: String, logPrefix: String
    ) -> ConnectionFailure? {
        if let refusal = error as? CameraHotspotJoinRefusal {
            return failure(for: refusal, logPrefix: logPrefix)
        }
        let platformError = error as NSError
        if platformError.domain == NEHotspotConfigurationErrorDomain,
            platformError.code == NEHotspotConfigurationError.alreadyAssociated.rawValue
        {
            return nil
        }
        if let refusal = CameraHotspotJoinRefusal(error: platformError, network: network) {
            return failure(for: refusal, logPrefix: logPrefix)
        }
        NSLog("%@ luna: hotspot apply failed %@ %d", logPrefix, platformError.domain, platformError.code)
        return ConnectionFailure.luna(
            .joinFailed, "wifi.join-refused",
            "The camera Wi-Fi could not be joined. Keep the camera powered on and accept the iOS Wi-Fi prompt.",
            phase: .joiningNetwork)
    }

    /// The raw platform code stays in the journal as a closed token; operator copy is shared.
    private nonisolated static func failure(
        for refusal: CameraHotspotJoinRefusal, logPrefix: String
    ) -> ConnectionFailure? {
        guard refusal.reason != .alreadyAssociated else { return nil }
        NSLog("%@ luna: %@", logPrefix, refusal.diagnosticsCode)
        return refusal.failure(integration: LunaCameraSession.integration)
    }
    #endif

    /// `remove` is the backend's hotspot owner; nil keeps the original direct call.
    static func leave(ssid: String, remove: (@MainActor (String) -> Void)? = nil) {
        #if os(iOS) && !targetEnvironment(macCatalyst) && !targetEnvironment(simulator)
            if let remove { remove(ssid) } else {
                NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
            }
        #endif
    }
}
