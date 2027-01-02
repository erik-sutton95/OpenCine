import Foundation

/// Evidence belonging to one UDP endpoint; socket/timeout ownership stays in the shell.
public struct DatalinkHandshakeAdmission: Sendable {
    private var epoch = 0
    public private(set) var acknowledged = false
    private var window: UInt16?
    private var received = DumlTransport.AckWindows()

    public init() {}

    public mutating func reset(epoch: Int) {
        guard epoch >= self.epoch else { return }
        self.epoch = epoch
        acknowledged = false
        window = nil
        received = .init()
    }

    public mutating func receive(_ bytes: [UInt8], epoch: Int) {
        guard epoch == self.epoch else { return }
        if DumlTransport.isHandshake(bytes) { acknowledged = true }
        // Publish the opening sequence and peer cursors together. A long status datagram
        // may carry DUML frames in the same byte positions as a 34-byte window.
        if let sequence = MulticamCommands.controlSequence(fromInitialWindow: bytes),
            let telemetry = DumlTransport.ackWindows(fromTelemetry: bytes) {
            if window == nil { window = sequence }
            received.merge(telemetry: telemetry)
            received.video = telemetry.video
        } else if bytes.count >= 8, bytes[6] == DumlTransport.PktType.ackedData.rawValue {
            received = received.advancing(datagram: bytes)
        }
    }

    public var initialCommandSequence: UInt16? {
        guard acknowledged else { return nil }
        return window
    }

    public var hasInitialWindow: Bool { window != nil }

    /// Once admitted every group has been observed, including a possible zero value.
    /// Group 0 is the telemetry seed until the video depacketizer consumes a packet.
    package var ackWindows: DumlTransport.AckWindows? {
        initialCommandSequence == nil ? nil : received
    }
}
