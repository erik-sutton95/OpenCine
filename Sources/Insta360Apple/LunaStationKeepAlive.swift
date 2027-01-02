import Insta360Protocol
import OpenCineCore

/// Firmware 1.2.7 leaves station mode about a minute after joining. A 200 only
/// accepts the request. The matching 8232 tells us whether the lease was renewed.
@MainActor
struct LunaStationKeepAlive {
    var send: @MainActor (LunaRequest) async throws -> Void
    var clock: HostClock
    var isCurrent: @MainActor () -> Bool
    var log: @MainActor (String) -> Void
    var events = LunaStationEvents()
    var joinedAt: MonotonicInstant?
    var recover: @MainActor () -> Void = {}

    static func needsRenewal(_ firmware: String?) -> Bool {
        firmware == "1.2.7" || firmware == "v1.2.7"
    }

    /// Keep a full command timeout available before the firmware deadline.
    static let lifetime = Duration.seconds(60)
    static let responseBudget = Duration.seconds(10)

    func run(_ network: LunaStationNetwork, firmware: String?, warn: (String) -> Void) async {
        guard !Task.isCancelled, isCurrent(), Self.needsRenewal(firmware) else { return }
        guard network.password.isEmpty else {
            warn(
                "This camera may leave Wi-Fi after a minute. Renewal would send the password unencrypted, "
                    + "so it is off. Use Camera Wi-Fi for a longer session.")
            return
        }
        guard let request = try? LunaProtocol.stationKeepAliveRequest(ssid: network.ssid, password: "")
        else { return }
        var expires = (joinedAt ?? clock.now()) + Self.lifetime
        var failures = 0
        while !Task.isCancelled, isCurrent() {
            let started = clock.now()
            let deadline = started + Self.responseBudget
            guard deadline <= expires else { recover(); return }
            // One outstanding renewal on this link. Keep notifications arriving before the ACK.
            events.clear()
            var confirmed = false
            do {
                try await send(request)
                while !Task.isCancelled, isCurrent(), clock.now() < deadline {
                    guard let event = await events.next(within: deadline - clock.now(), on: clock)
                    else { break }
                    guard clock.now() < deadline else { break }
                    guard case .result(let result) = event, result.ssid == network.ssid,
                        result.answers(ssid: network.ssid, password: "") else { continue }
                    confirmed = result.outcome == .joined
                    break
                }
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
            }
            guard !Task.isCancelled, isCurrent() else { return }
            let next: MonotonicInstant
            if confirmed {
                expires = started + Self.lifetime
                if failures > 0 { log("luna: station keep-alive answered again") }
                failures = 0
                next = started + LunaProtocol.stationKeepAliveInterval
            } else {
                failures += 1
                log("luna: station keep-alive not confirmed (\(failures) in a row)")
                next = clock.now() + .seconds(5)
                guard next + Self.responseBudget < expires else { recover(); return }
            }
            let delay = next - clock.now()
            if delay > .zero {
                do { try await clock.sleep(delay) } catch { return }
            }
        }
    }
}
