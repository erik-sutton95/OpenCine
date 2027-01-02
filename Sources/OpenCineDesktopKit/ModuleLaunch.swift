#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation

/// Created by a dock-launched module and delivered only over the inherited socket.
/// A matching process is a candidate until it also proves this launch's secret.
public struct ModuleLaunch: Codable, Equatable, Sendable {
    public let moduleID: String
    public let slot: Int
    public let processID: Int32
    public let port: UInt16
    public let secret: Data

    public init(moduleID: String, slot: Int, processID: Int32, port: UInt16, secret: Data) {
        self.moduleID = moduleID
        self.slot = slot
        self.processID = processID
        self.port = port
        self.secret = secret
    }

    public enum Action: Equatable, Sendable {
        case launch
        case reconnect(ModuleLaunch)
        case conflict
    }

    /// The caller checks the bundle and executable. Never treat a PID, even a
    /// persisted one, as authority to signal or attach to a running process.
    public static func action(
        moduleID: String, slot: VirtualCameraSlot, running: [Int32], saved: ModuleLaunch?
    ) -> Action {
        guard !running.isEmpty else { return .launch }
        guard let saved, running == [saved.processID], saved.processID > 0,
            saved.moduleID == moduleID, saved.slot == slot.number,
            saved.port != 0, saved.secret.count == 32
        else { return .conflict }
        return .reconnect(saved)
    }
}
#endif
