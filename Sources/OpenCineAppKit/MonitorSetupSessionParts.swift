import Foundation
import MonitorPresentation

/// The monitor preset part keys the shared owners use. An app's own parts take other keys.
/// Kotlin twin: `MonitorSetupPartKeys`.
public enum MonitorSetupPartKeys {
    public static let assist = "assist"
    public static let cleanPins = "cleanPins"
    public static let panels = "panels"
    public static let toolBar = "toolBar"
    public static let look = "look"
    /// `MonitorInterfaceLayoutModel`: the readout tiles shown and the camera values size.
    public static let interface = "interface"
    public static func display(_ mode: MonitorDisplayMode) -> String { "display.\(mode.rawValue)" }
}

@available(macOS 14, *)
extension MonitorOperatorSessionModel {
    /// The monitor preset parts this owner holds: the view assists with their options, guides,
    /// peaking and the LUT's arming and exposure; the clean-view pins; and each DISP layout,
    /// which includes the tool bar and readouts shown. None of them is a camera value.
    public var setupParts: [MonitorSetupPart] {
        let assist = self.assist
        let assistPart = MonitorSetupPart.codable(MonitorSetupPartKeys.assist,
            capture: { MonitorAssistSnapshot(assist) }, apply: { assist.restore($0) },
            summary: { snapshot in snapshot.tools.compactMap { MonitorAssistTool(rawValue: $0)?.chipLabel } })
        let pins = MonitorSetupPart.codable(MonitorSetupPartKeys.cleanPins,
            capture: { assist.cleanViewPinnedTools.map(\.rawValue).sorted() },
            apply: { (raw: [String]) in
                assist.restoreCleanViewPins(Set(raw.compactMap(MonitorAssistSelection.init(rawValue:))))
            })
        let layouts = MonitorDisplayMode.allCases.map { mode in
            MonitorSetupPart.codable(MonitorSetupPartKeys.display(mode),
                capture: { [weak self] in self?.chrome(for: mode) },
                apply: { [weak self] (chrome: MonitorDisplayChrome) in self?.restore(chrome, for: mode) })
        }
        return [assistPart, pins] + layouts
    }

    private func restore(_ chrome: MonitorDisplayChrome, for mode: MonitorDisplayMode) {
        switch mode {
        case .live: live = chrome
        case .clean: clean = chrome
        case .command: command = chrome
        }
    }
}

extension MonitorToolUsagePreferences {
    /// The tool bar's order (its usage ranking) as a monitor preset part. Hosts that keep the
    /// ranking in a model of their own compose `MonitorSetupPart.codable` over it instead.
    @MainActor
    public var setupPart: MonitorSetupPart {
        .codable(MonitorSetupPartKeys.toolBar, capture: { [self] in value }, apply: { [self] in value = $0 })
    }
}
