#if os(iOS)
import Foundation
import Observation
import OpenCineAppKit

public enum MonitorVoiceAction: String, CaseIterable, Identifiable {
    case start, stop, preset

    public var id: String { rawValue }

    fileprivate init(_ command: VoiceCommand) {
        switch command {
        case .start: self = .start
        case .stop: self = .stop
        case .preset, .nextPreset, .previousPreset: self = .preset
        }
    }
}

@MainActor @Observable
public final class MonitorVoicePreferences {
    private let key: String
    private let storage: UserDefaults
    private var overrides: [String: Bool]

    public init(storage: UserDefaults, key: String = "monitor.voice.actions") {
        precondition(!key.isEmpty)
        self.storage = storage
        self.key = key
        let saved = storage.dictionary(forKey: key) as? [String: Bool] ?? [:]
        overrides = saved.filter { MonitorVoiceAction(rawValue: $0.key) != nil }
    }

    var hasEnabledAction: Bool { MonitorVoiceAction.allCases.contains(where: isEnabled) }

    public func isEnabled(_ action: MonitorVoiceAction) -> Bool {
        overrides[action.rawValue] ?? true
    }

    public func setEnabled(_ enabled: Bool, for action: MonitorVoiceAction) {
        overrides[action.rawValue] = enabled
        storage.set(overrides, forKey: key)
    }

    public func allows(_ command: VoiceCommand) -> Bool {
        isEnabled(MonitorVoiceAction(command))
    }
}
#endif
