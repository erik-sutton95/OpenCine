#if os(iOS)
import Foundation
import MonitorPresentation

/// Display only. Keep the shared presentation values and service/route identifiers unchanged.
enum LiveStreamDisplayCopy {
    /// Numbers always use a dot, as the shared presentation (`LiveStreamCopy`) and Android do.
    private static let dotDecimals = Locale(identifier: "en_US_POSIX")

    static func quality(_ quality: LiveStreamQuality) -> String {
        let resolution = "\(min(quality.width, quality.height))p"
        let size = quality.isVertical
            ? String(localized: "\(resolution) vertical", bundle: .module) : resolution
        let picture = switch quality.kind {
        case .source: size
        case .upscaled: String(localized: "\(size) upscaled", bundle: .module)
        case .camera: String(localized: "\(size) from camera", bundle: .module)
        }
        let fps = quality.framesPerSecond.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Self.dotDecimals))
        let bitrate = LiveStreamCopy.bitrate(quality.videoBitrateBps)
        return String(localized: "\(picture), \(fps) fps, \(bitrate)", bundle: .module)
    }

    static func notice(_ end: LiveStreamEnd) -> String? {
        if case .refused(let reason) = end {
            let detail = MonitorLocalization.text(reason)
            return String(localized: "The service refused the stream: \(detail). Check the stream key and server.", bundle: .module)
        }
        return end.notice.map(MonitorLocalization.text)
    }

    static func title(_ title: String) -> String {
        // The shared display value includes the formatted timer in the running state.
        guard title.hasPrefix("LIVE ") else { return MonitorLocalization.text(title) }
        let timer = String(title.dropFirst("LIVE ".count))
        return String(localized: "LIVE \(timer)", bundle: .module)
    }

    static func compactStatus(_ status: LiveStreamStatusState, quality: LiveStreamQuality?) -> String {
        var parts: [String] = []
        if let quality { parts.append("\(min(quality.width, quality.height))p") }
        parts.append(status.bitrateText)
        if status.droppedGroups > 0 {
            parts.append(String(localized: "\(status.droppedGroups) dropped", bundle: .module))
        }
        parts.append(MonitorLocalization.text(status.healthText.lowercased()))
        return parts.joined(separator: " · ")
    }

    static func controlAccessibility(_ state: LiveStreamMonitorState) -> String {
        if let status = state.status {
            switch status.phase {
            case .live:
                let elapsed = spokenElapsed(status.elapsedSeconds)
                return String(localized: "Live for \(elapsed)", bundle: .module)
            case .reconnecting(let attempt):
                return String(localized: "Reconnecting, attempt \(attempt)", bundle: .module)
            default: break
            }
        }
        if state.control.title == "Connecting" {
            return String(localized: "Connecting to \(state.serviceName)", bundle: .module)
        }
        return MonitorLocalization.text(state.control.accessibilityLabel)
    }

    static func controlHint(_ state: LiveStreamMonitorState) -> String {
        if state.control.tap == .confirmStart {
            return String(localized: "Starts streaming to \(state.serviceName)", bundle: .module)
        }
        return MonitorLocalization.text(state.control.accessibilityHint)
    }

    static func pillAccessibility(_ state: LiveStreamPillState) -> String {
        switch state.phase {
        case .live:
            let elapsed = spokenElapsed(state.elapsedSeconds)
            return String(localized: "Live on \(state.serviceName) for \(elapsed)", bundle: .module)
        case .reconnecting(let attempt):
            return String(localized: "Reconnecting to \(state.serviceName), attempt \(attempt)", bundle: .module)
        case .authorizing, .preparing: return MonitorLocalization.text(state.title)
        case .connecting, .idle, .ended:
            return String(localized: "Connecting to \(state.serviceName)", bundle: .module)
        }
    }

    private static func spokenElapsed(_ elapsed: Int) -> String {
        let seconds = max(0, elapsed)
        let hours = seconds / 3600
        let minutes = seconds / 60 % 60
        let remainder = seconds % 60
        var units: [String] = []
        if hours > 0 {
            units.append(hours == 1 ? MonitorLocalization.text("1 hour") : String(localized: "\(hours) hours", bundle: .module))
        }
        if minutes > 0 {
            units.append(minutes == 1 ? MonitorLocalization.text("1 minute") : String(localized: "\(minutes) minutes", bundle: .module))
        }
        if remainder > 0 || units.isEmpty {
            units.append(remainder == 1 ? MonitorLocalization.text("1 second") : String(localized: "\(remainder) seconds", bundle: .module))
        }
        return units.joined(separator: " ")
    }

    static func statusAccessibility(_ status: LiveStreamStatusState) -> String {
        let elapsed = spokenElapsed(status.elapsedSeconds)
        let rate = status.sentBitrateBps
        let bitrate: String
        if rate >= 1_000_000 {
            let number = Double(rate) / 1_000_000
            let megabits = number.formatted(.number.precision(.fractionLength(0...1)).grouping(.never).locale(Self.dotDecimals))
            bitrate = String(localized: "\(megabits) megabits per second", bundle: .module)
        } else {
            bitrate = String(localized: "\(max(0, rate) / 1000) kilobits per second", bundle: .module)
        }
        let health = switch status.health {
        case .good: MonitorLocalization.text("good")
        case .congested: MonitorLocalization.text("slow")
        case .offline: MonitorLocalization.text("offline")
        }
        return String(localized: "Streaming for \(elapsed). Sending \(bitrate). \(status.droppedGroups) dropped. Connection \(health).", bundle: .module)
    }
}
#endif
