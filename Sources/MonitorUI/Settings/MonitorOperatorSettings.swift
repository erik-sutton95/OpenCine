#if os(iOS)
import SwiftUI

/// Common touch safety choices. The host owns persistence and supplies optional domain copy.
public struct MonitorOperatorSafetySettings: View {
    @Binding private var recordConfirmation: Bool
    @Binding private var haptics: Bool
    @Binding private var keepScreenAwake: Bool
    private let hapticsHelp: String
    private let keepScreenAwakeHelp: String
    private let feedback: () -> Void

    public init(
        recordConfirmation: Binding<Bool>, haptics: Binding<Bool>, keepScreenAwake: Binding<Bool>,
        hapticsHelp: String = localized("Short confirmation pulses for switches, settings and controls."),
        keepScreenAwakeHelp: String = localized("Prevents auto-lock while this app is open. A monitor should stay lit."),
        feedback: @escaping () -> Void = {}
    ) {
        self._recordConfirmation = recordConfirmation; self._haptics = haptics
        self._keepScreenAwake = keepScreenAwake; self.hapticsHelp = hapticsHelp
        self.keepScreenAwakeHelp = keepScreenAwakeHelp; self.feedback = feedback
    }

    public var body: some View {
        MonitorSettingsRowCard(title: localized("Touch & safety")) {
            MonitorSettingsSwitchInlineRow(
                title: localized("Record confirmation"), help: localized("Ask before starting or stopping recording to prevent mistaps."),
                showTopDivider: false, isOn: recordConfirmation, feedback: feedback
            ) { recordConfirmation.toggle() }
            MonitorSettingsSwitchInlineRow(title: localized("Haptics"), help: hapticsHelp,
                isOn: haptics, feedback: feedback) { haptics.toggle() }
            MonitorSettingsSwitchInlineRow(title: localized("Keep screen awake"), help: keepScreenAwakeHelp,
                isOn: keepScreenAwake, feedback: feedback) { keepScreenAwake.toggle() }
        }
    }
}

/// A panel preference changes the monitor display, independently of camera capture settings.
public struct MonitorPanelSettings: View {
    private let hdrDisplay: Binding<Bool>?
    private let help: String
    private let recordingBorder: Binding<Bool>?
    private let recordingBorderHelp: String
    private let deviceBattery: Binding<Bool>?
    private let deviceBatteryHelp: String
    private let feedback: () -> Void

    public init(hdrDisplay: Binding<Bool>, help: String, feedback: @escaping () -> Void = {}) {
        self.init(hdrDisplay: Optional(hdrDisplay), help: help, recordingBorder: nil, recordingBorderHelp: "",
            feedback: feedback)
    }
    /// The Panel card's optional rows: HDR display, the REC border switch, then the device
    /// battery chip's switch.
    public init(hdrDisplay: Binding<Bool>?, help: String, recordingBorder: Binding<Bool>?,
        recordingBorderHelp: String, deviceBattery: Binding<Bool>? = nil, deviceBatteryHelp: String = "",
        feedback: @escaping () -> Void = {}) {
        self.hdrDisplay = hdrDisplay; self.help = help; self.recordingBorder = recordingBorder
        self.recordingBorderHelp = recordingBorderHelp; self.deviceBattery = deviceBattery
        self.deviceBatteryHelp = deviceBatteryHelp; self.feedback = feedback
    }
    public var body: some View {
        MonitorSettingsRowCard(title: localized("Panel")) {
            if let hdrDisplay {
                MonitorSettingsSwitchInlineRow(title: localized("HDR display"), help: help, showTopDivider: false,
                    isOn: hdrDisplay.wrappedValue, feedback: feedback) { hdrDisplay.wrappedValue.toggle() }
            }
            if let recordingBorder {
                MonitorSettingsSwitchInlineRow(title: localized("Recording Border"), help: recordingBorderHelp,
                    showTopDivider: hdrDisplay != nil, isOn: recordingBorder.wrappedValue,
                    feedback: feedback) { recordingBorder.wrappedValue.toggle() }
            }
            if let deviceBattery {
                MonitorSettingsSwitchInlineRow(title: localized("Device Battery"), help: deviceBatteryHelp,
                    showTopDivider: hdrDisplay != nil || recordingBorder != nil, isOn: deviceBattery.wrappedValue,
                    feedback: feedback) { deviceBattery.wrappedValue.toggle() }
            }
        }
    }
}
#endif
