#if os(iOS)
import MonitorPresentation
import MonitorUI
import OpenCineAppKit
import SwiftUI

/// Owns the common display rows, resets and clean pins over existing namespaced values, one
/// section per DISP mode the source offers.
public struct MonitorOperatorDisplaySections<Looks: MonitorLookProvider>: View {
    private let modes: [MonitorDisplayMode]
    private let chrome: (MonitorDisplayMode) -> Binding<MonitorDisplayChrome>
    private let assist: MonitorAssistState<Looks>
    private let available: Set<MonitorDisplayChrome.Section>
    private let edit: ((MonitorDisplayMode) -> Void)?
    private let feedback: () -> Void
    private let focusAccessory: Bool

    /// `focusAccessory`: the host composes an on-picture focus accessory, so its Focus Panel row
    /// shows. Without one the row never appears, whatever `available` holds.
    public init(modes: [MonitorDisplayMode], chrome: @escaping (MonitorDisplayMode) -> Binding<MonitorDisplayChrome>,
        assist: MonitorAssistState<Looks>, available: Set<MonitorDisplayChrome.Section>,
        edit: ((MonitorDisplayMode) -> Void)?, feedback: @escaping () -> Void, focusAccessory: Bool = false) {
        self.modes = modes; self.chrome = chrome; self.assist = assist
        self.available = available; self.edit = edit; self.feedback = feedback
        self.focusAccessory = focusAccessory
    }

    private var offered: Set<MonitorDisplayChrome.Section> {
        var sections = available
        if focusAccessory { sections.insert(.focusAccessory) } else { sections.remove(.focusAccessory) }
        return sections
    }

    public var body: some View {
        MonitorDisplaySections(sections: modes.map { mode in
            let chrome = chrome(mode)
            return MonitorDisplaySection(id: mode.rawValue, title: mode.settingsTitle,
                caption: mode.settingsCaption,
                reset: { feedback(); chrome.wrappedValue = MonitorDisplayChrome.defaults(for: mode) },
                editHint: localized("Opens the monitor with an eye on each element you can show or hide."),
                edit: edit.map { action in { action(mode) } },
                unavailableEditHelp: localized("Connect to arrange this on the monitor."),
                visibility: Self.order.filter { offered.contains($0) && MonitorDisplayChrome.isConfigurable($0, in: mode) }
                    .map { section in
                    MonitorDisplayToggle(id: mode.rawValue + "." + Self.title(section),
                        title: Self.title(section), isOn: chrome.wrappedValue.isVisible(section),
                        help: Self.help(section)) {
                        feedback(); chrome.wrappedValue.toggle(section)
                    }
                }, pinsTitle: localized("View assists that stay on in clean view"),
                pins: mode == .clean ? MonitorAssistSelection.offeringTeleprompter(
                    MonitorAssistSelection.cleanPinCases, available: assist.offers(.teleprompter)).map { tool in
                    MonitorDisplayToggle(id: "clean.pin." + tool.rawValue, title: tool.displaySettingsTitle,
                        isOn: assist.cleanViewPinnedTools.contains(tool),
                        accessibilityLabel: localized("Keep \(tool.displaySettingsTitle) in clean view")) {
                        feedback(); assist.toggleCleanViewPin(tool)
                    }
                } : []
            )
        })
    }

    private static var order: [MonitorDisplayChrome.Section] {
        [.statusBar, .toolBar, .cameraValues, .lockButton, .batteries, .recReadout, .timecode,
         .format, .codec, .color, .storage, .fps, .railRecord, .railMedia, .railSettings, .zoomChip,
         .gimbalStick, .focusBox, .focusAccessory]
    }
    private static func title(_ section: MonitorDisplayChrome.Section) -> String {
        section == .focusBox ? localized("AF Box") : section.title
    }
    private static func help(_ section: MonitorDisplayChrome.Section) -> String {
        switch section {
        case .statusBar: localized("REC, timecode, format, and FPS along the top of the feed.")
        case .toolBar: localized("The view-assist strip under the feed.")
        case .cameraValues: localized("ISO, shutter, white balance, and the rest of the capture strip.")
        case .lockButton: localized("Side-rail lock. Remounts while the interface is locked.")
        case .batteries: localized("Phone and camera battery cluster.")
        case .recReadout: localized("Standby / recording chip on the status bar.")
        case .timecode: localized("Running timecode on the status bar.")
        case .format: localized("Recording resolution and frame rate.")
        case .codec: localized("Recording codec chip on the status bar.")
        case .color: localized("Color mode chip on the status bar.")
        case .storage: localized("Remaining media time on the status bar.")
        case .fps: localized("Live-view rate and link bars.")
        case .railRecord: localized("Rail record lamp. Stays available while rolling.")
        case .railMedia: localized("Rail media button.")
        case .railSettings: localized("Rail settings button. Always an escape hatch.")
        case .zoomChip: localized("Live zoom readout on the feed.")
        case .gimbalStick: localized("On-screen gimbal stick.")
        case .focusBox: localized("Focus and face-tracking brackets on the feed.")
        case .focusAccessory: localized("Focus setup and transport on the feed. A running move keeps Stop and Pause in every view.")
        }
    }
}
#endif
