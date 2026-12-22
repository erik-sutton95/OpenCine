#if os(iOS)
import MonitorUI
import OpenCineAppKit
import OpenCineAppKitApple
import SwiftUI

struct MonitorSettingsVoiceCard: View {
    let preferences: MonitorVoicePreferences
    let feedback: () -> Void

    var body: some View {
        MonitorSettingsRowCard(title: MonitorVoiceCopy.title) {
            Text(MonitorVoiceCopy.intro)
                .font(MonitorTheme.font(12))
                .foregroundStyle(MonitorTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(MonitorVoiceAction.allCases) { action in
                let (title, phrases) = copy(for: action)
                MonitorSettingsSwitchInlineRow(title: title, help: phrases, isOn: preferences.isEnabled(action),
                    identifier: "monitor.settings.voice.\(action.rawValue)", feedback: feedback) {
                    preferences.setEnabled(!preferences.isEnabled(action), for: action)
                }
            }
        }
    }

    private func copy(for action: MonitorVoiceAction) -> (String, String) {
        switch action {
        case .start: (MonitorVoiceCopy.startTitle, MonitorVoiceCopy.startHelp)
        case .stop: (MonitorVoiceCopy.stopTitle, MonitorVoiceCopy.stopHelp)
        case .preset: (MonitorVoiceCopy.presetTitle, MonitorVoiceCopy.presetHelp)
        }
    }
}
#endif
