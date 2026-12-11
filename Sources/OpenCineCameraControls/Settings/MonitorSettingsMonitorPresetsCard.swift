#if os(iOS)
import MonitorUI
import OpenCineAppKit
import SwiftUI

/// The Display tab's monitor presets card: save the monitor's setup as a new preset, tap a preset
/// to apply it, touch and hold one to save over it, rename it or delete it. Nothing here reaches
/// the camera. Kotlin twin: `SettingsMonitorPresets`.
struct MonitorSettingsMonitorPresetsCard: View {
    let model: MonitorSetupPresetsModel
    let feedback: () -> Void
    private typealias Copy = MonitorSetupPresetCopy
    private enum Prompt: Identifiable {
        case saveNew, rename(MonitorSetupPreset), saveOver(MonitorSetupPreset), delete(MonitorSetupPreset)
        var id: String {
            switch self {
            case .saveNew: "new"
            case .rename(let preset): localized("rename.") + preset.id
            case .saveOver(let preset): localized("over.") + preset.id
            case .delete(let preset): localized("delete.") + preset.id
            }
        }
    }
    @State private var naming: Prompt?
    @State private var confirming: Prompt?
    @State private var name = ""

    var body: some View {
        MonitorSettingsRowCard(title: Copy.title) {
            MonitorSettingsInlineRow(title: Copy.saveNew, help: Copy.help, showTopDivider: false) {
                MonitorSettingsActionPill(title: localized("Save")) {
                    feedback(); name = ""; naming = .saveNew
                }
                .accessibilityLabel(Copy.saveNew)
                .accessibilityIdentifier("monitor.settings.monitorPresets.save")
            }
            if model.presets.isEmpty { note(Copy.empty) }
            ForEach(model.presets) { preset in row(preset) }
            if let message = model.message {
                note(message).accessibilityIdentifier("monitor.settings.monitorPresets.message")
            }
        }
        .alert(namingTitle, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }),
            presenting: naming) { prompt in
            TextField(model.suggestedName, text: $name)
            Button(localized("Save")) {
                switch prompt {
                case .rename(let preset): model.rename(preset.id, to: name)
                default: model.saveNew(name: name)
                }
            }
            Button(localized("Cancel"), role: .cancel) {}
        } message: { prompt in
            if case .saveNew = prompt { Text("Saves the monitor as it is now. The camera is unchanged.", bundle: .module) }
        }
        .alert(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            presenting: confirming) { prompt in
            switch prompt {
            case .saveOver(let preset):
                Button(Copy.saveOver) { model.saveOver(preset.id) }
            case .delete(let preset):
                Button(Copy.delete, role: .destructive) { model.delete(preset.id) }
            default: EmptyView()
            }
            Button(localized("Cancel"), role: .cancel) {}
        } message: { prompt in
            switch prompt {
            case .saveOver(let preset): Text("\(preset.name) takes the monitor as it is now.", bundle: .module)
            case .delete(let preset): Text(Copy.deleteMessage(preset.name))
            default: EmptyView()
            }
        }
    }

    private var namingTitle: String {
        if case .rename = naming { return localized("Rename preset") }
        return Copy.saveNew
    }

    private var confirmTitle: String {
        if case .delete = confirming { return localized("Delete preset?") }
        return localized("Save over preset?")
    }

    private func row(_ preset: MonitorSetupPreset) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(MonitorTheme.border).frame(height: 1)
            Button {
                feedback(); model.apply(preset.id)
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preset.name).font(MonitorTheme.font(13, weight: .semibold))
                            .foregroundStyle(MonitorTheme.text).lineLimit(1)
                        Text(model.summary(preset)).font(MonitorTheme.font(11))
                            .foregroundStyle(MonitorTheme.muted).lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Text(Copy.apply.uppercased()).font(MonitorTheme.font(10.5, weight: .bold)).kerning(0.6)
                        .foregroundStyle(MonitorTheme.accent)
                }
                .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button(Copy.saveOver) { feedback(); confirming = .saveOver(preset) }
                Button(Copy.rename) { feedback(); name = preset.name; naming = .rename(preset) }
                Button(Copy.delete, role: .destructive) { feedback(); confirming = .delete(preset) }
            }
            .accessibilityLabel(preset.name)
            .accessibilityValue(model.summary(preset))
            .accessibilityHint(Copy.rowHelp)
            .accessibilityAction(named: Copy.saveOver) { confirming = .saveOver(preset) }
            .accessibilityAction(named: Copy.rename) { name = preset.name; naming = .rename(preset) }
            .accessibilityAction(named: Copy.delete) { confirming = .delete(preset) }
            .accessibilityIdentifier("monitor.settings.monitorPresets.apply")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(MonitorTheme.font(11)).foregroundStyle(MonitorTheme.muted)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 8)
    }
}
#endif
