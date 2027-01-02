import Insta360Protocol
import OpenCineCore

/// Renews open networks only. Firmware v1.2.7 leaves the network about
/// 60 s after each join, so while the control link is open the join is sent again at once and then
/// every `LunaProtocol.stationKeepAliveInterval` (`LunaProtocol.stationKeepAliveRequest`). A failed
/// send is logged and the next one tried on time; the control link's own checks end the connection.
/// The log never shows the password.
@MainActor
struct LunaStationKeepAlive {
    /// Sends one request over the control link on the setup's network.
    var send: @MainActor (LunaRequest) async throws -> Void
    var clock: HostClock
    /// False once the connection this keep-alive belongs to is gone.
    var isCurrent: @MainActor () -> Bool
    var log: @MainActor (String) -> Void
    var interval: Duration = LunaProtocol.stationKeepAliveInterval

    /// Only 1.2.7 has demonstrated the 60 second timeout. The Bluetooth session
    /// is gone by now. A join without a required password is not a verified renewal.
    func run(_ network: LunaStationNetwork, firmware: String?, warn: (String) -> Void) async {
        guard !Task.isCancelled, isCurrent(), firmware == "1.2.7" || firmware == "v1.2.7" else { return }
        guard network.password.isEmpty else {
            warn(
                "This camera may leave Wi-Fi after a minute. Renewal would send the password unencrypted, "
                    + "so it is off. Use Camera Wi-Fi for a longer session.")
            return
        }
        guard let request = try? LunaProtocol.stationKeepAliveRequest(ssid: network.ssid, password: "")
        else { return }
        var failures = 0
        while !Task.isCancelled, isCurrent() {
            do {
                try await send(request)
                if failures > 0 { log("luna: station keep-alive answered again") }
                failures = 0
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                failures += 1
                log("luna: station keep-alive not answered (\(failures) in a row)")
            }
            do { try await clock.sleep(interval) } catch { return }
        }
    }
}
