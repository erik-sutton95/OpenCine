import Foundation
import OpenCineDJI

/// A setter acknowledgement only confirms receipt. Keep the cleanup obligation until
/// the camera reports its own access point, even when the setter reply was lost.
@MainActor
enum AccessPointRestoration {
    struct Unconfirmed: LocalizedError {
        var errorDescription: String? {
            "Could not confirm the camera's Wi-Fi access point. Keep the camera nearby and retry."
        }
    }

    static func run(
        next: () -> UInt16,
        exchange: (Duml.Frame, TimeInterval) async throws -> Duml.Frame,
        pause: (Duration) async throws -> Void,
        log: (String) -> Void
    ) async throws {
        func read(_ frame: Duml.Frame, timeout: TimeInterval) async throws -> [UInt8]? {
            try Task.checkCancellation()
            do {
                return try await exchange(frame, timeout).payload
            } catch DjiAppleConnectionRun.Failure.timeout {
                return nil
            } catch MultiviewFailure.timeout {
                return nil
            }
        }

        let reply = try await read(MulticamCommands.stationMode(false, seq: next()), timeout: 12)
        log("AP switch accepted=\(reply == [0] || reply == [0, 0])")
        var previous: [UInt8]?
        for poll in 1...15 {
            let role = try await read(MulticamCommands.wifiWorkMode(seq: next()), timeout: 4)
            log("AP readback \(poll): \(role.map { Duml.hex($0) } ?? "no reply")")
            try Task.checkCancellation()
            if MulticamStationPolicy.accessPointRestored(previous: previous, current: role) { return }
            previous = role
            if poll < 15 { try await pause(.seconds(1)) }
        }
        throw Unconfirmed()
    }
}
