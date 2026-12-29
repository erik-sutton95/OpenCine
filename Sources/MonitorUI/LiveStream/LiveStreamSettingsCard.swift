#if os(iOS)
import MonitorPresentation
import SwiftUI

/// What the live stream card can ask for. The composition layer validates and stores; the card
/// never sees a saved key.
public struct LiveStreamSettingsActions {
    public var selectService: (String) -> Void
    public var setServer: (String) -> Void
    /// Saves a pasted key (and the entered server, for services that need one).
    public var saveKey: (String) -> Void
    public var removeKey: () -> Void
    public var setShowOnMonitor: (Bool) -> Void
    /// Chooses a Quality option by id.
    public var selectQuality: (String) -> Void

    public init(
        selectService: @escaping (String) -> Void, setServer: @escaping (String) -> Void,
        saveKey: @escaping (String) -> Void, removeKey: @escaping () -> Void,
        setShowOnMonitor: @escaping (Bool) -> Void, selectQuality: @escaping (String) -> Void = { _ in }
    ) {
        self.selectQuality = selectQuality
        self.selectService = selectService
        self.setServer = setServer
        self.saveKey = saveKey
        self.removeKey = removeKey
        self.setShowOnMonitor = setShowOnMonitor
    }
}

/// The Sharing tab's live stream card: service, server, stream key, quality, the monitor switch and
/// why going live is not possible right now. Kotlin twin: `LiveStreamSettingsCard` (part 3).
public struct LiveStreamSettingsCard: View {
    let state: LiveStreamSettingsState
    let actions: LiveStreamSettingsActions
    let feedback: () -> Void
    @State private var pastedKey = ""
    @State private var server = ""
    @State private var confirmingRemove = false

    public init(state: LiveStreamSettingsState, actions: LiveStreamSettingsActions, feedback: @escaping () -> Void = {}) {
        self.state = state
        self.actions = actions
        self.feedback = feedback
    }

    public var body: some View {
        MonitorSettingsRowCard(title: MonitorLocalization.text(LiveStreamCopy.cardTitle)) {
            serviceRow
            if let hint = state.selected?.keyHint {
                note(MonitorLocalization.text(hint)).accessibilityIdentifier("monitor.livestream.keyHint")
            }
            if state.showsServer { serverRow }
            if state.showsPlainWarning {
                warning(MonitorLocalization.text(state.plainWarning)).accessibilityIdentifier("monitor.livestream.plainWarning")
            }
            keyRow
            if let problem = state.problem {
                warning(MonitorLocalization.text(problem.text)).accessibilityIdentifier("monitor.livestream.serverProblem")
            }
            if state.showsQualityPicker {
                qualityPickerRow
                Text(qualityLine).font(MonitorTheme.font(12, weight: .semibold))
                    .foregroundStyle(MonitorTheme.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityIdentifier("monitor.livestream.quality")
                if let detail = state.qualityDetail {
                    note(MonitorLocalization.text(detail)).accessibilityIdentifier("monitor.livestream.qualityDetail")
                }
            } else {
                MonitorSettingsInlineRow(title: MonitorLocalization.text(LiveStreamCopy.qualityTitle)) {
                    Text(qualityLine).font(MonitorTheme.font(12, weight: .semibold))
                        .foregroundStyle(MonitorTheme.secondary).multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("monitor.livestream.quality")
                }
            }
            if state.selected?.vertical == true {
                let height = state.sourceHeight ?? 720
                let width = height * 9 / 16
                note(String(localized: "This service takes a vertical picture: the stream is a 9:16 center crop of the camera picture, about \(width) pixels wide from a \(height)p feed before scaling.", bundle: .module))
                    .accessibilityIdentifier("monitor.livestream.verticalNote")
            }
            MonitorSettingsSwitchInlineRow(title: MonitorLocalization.text(LiveStreamCopy.showOnMonitorTitle), isOn: state.showOnMonitor,
                identifier: "monitor.livestream.showOnMonitor", feedback: feedback) {
                actions.setShowOnMonitor(!state.showOnMonitor)
            }
            if let reason = state.eligibilityNote {
                warning(MonitorLocalization.text(reason)).accessibilityIdentifier("monitor.livestream.eligibility")
            }
            if state.isLocked {
                note(MonitorLocalization.text(LiveStreamCopy.lockedWhileLive)).accessibilityIdentifier("monitor.livestream.lockedWhileLive")
            }
        }
        .onAppear { server = state.server }
        .onChange(of: state.server) { _, value in if value != server { server = value } }
        .onChange(of: state.selectedID) { _, _ in pastedKey = "" }
        .alert(MonitorLocalization.text(LiveStreamCopy.removeTitle), isPresented: $confirmingRemove) {
            Button(MonitorLocalization.text(LiveStreamCopy.remove), role: .destructive) { actions.removeKey() }
            Button(MonitorLocalization.text(LiveStreamCopy.cancel), role: .cancel) {}
        } message: {
            Text(String(format: MonitorLocalization.text("The key for %@ is deleted from this phone. You can paste it again later."), state.selected?.name ?? ""))
        }
    }

    private var qualityLine: String {
        state.quality.map(LiveStreamDisplayCopy.quality) ?? MonitorLocalization.text(state.qualityLine)
    }

    private var serviceRow: some View {
        MonitorSettingsInlineRow(title: MonitorLocalization.text(LiveStreamCopy.serviceTitle), showTopDivider: false) {
            Menu {
                ForEach(state.services) { service in
                    Button(MonitorLocalization.text(service.name)) { feedback(); actions.selectService(service.id) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(MonitorLocalization.text(state.selected?.name ?? "")).font(MonitorTheme.font(12, weight: .semibold))
                    MonitorIcon.chevronDown.frame(width: 11, height: 11)
                }
                .foregroundStyle(MonitorTheme.accent)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(MonitorTheme.accent.opacity(0.16), in: Capsule())
            }
            .monitorMenuStyle()
            .disabled(state.isLocked)
            .accessibilityLabel(MonitorLocalization.text(LiveStreamCopy.serviceTitle))
            .accessibilityValue(MonitorLocalization.text(state.selected?.name ?? ""))
            .accessibilityIdentifier("monitor.livestream.service")
        }
    }

    /// The Quality choices, as the service row's menu; an unavailable choice is listed disabled.
    private var qualityPickerRow: some View {
        MonitorSettingsInlineRow(title: MonitorLocalization.text(LiveStreamCopy.qualityTitle)) {
            Menu {
                ForEach(state.qualityOptions) { option in
                    Button(MonitorLocalization.text(option.title)) { feedback(); actions.selectQuality(option.id) }
                        .disabled(!option.isEnabled)
                }
            } label: {
                HStack(spacing: 6) {
                    Text(MonitorLocalization.text(state.selectedQuality?.title ?? "")).font(MonitorTheme.font(12, weight: .semibold))
                    MonitorIcon.chevronDown.frame(width: 11, height: 11)
                }
                .foregroundStyle(MonitorTheme.accent)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(MonitorTheme.accent.opacity(0.16), in: Capsule())
            }
            .monitorMenuStyle()
            .disabled(state.isLocked)
            .accessibilityLabel(MonitorLocalization.text(LiveStreamCopy.qualityTitle))
            .accessibilityValue(MonitorLocalization.text(state.selectedQuality?.title ?? ""))
            .accessibilityIdentifier("monitor.livestream.qualityChoice")
        }
    }

    private var serverRow: some View {
        MonitorSettingsInlineRow(title: MonitorLocalization.text(LiveStreamCopy.serverTitle), stacked: true) {
            TextField(state.serverPlaceholder, text: $server)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .font(MonitorTheme.font(12)).foregroundStyle(MonitorTheme.text)
                .padding(.horizontal, 10).frame(height: 36)
                .background(MonitorTheme.background.opacity(0.5), in: RoundedRectangle(cornerRadius: MonitorTheme.radius))
                .overlay(RoundedRectangle(cornerRadius: MonitorTheme.radius).stroke(MonitorTheme.border))
                .disabled(state.isLocked || state.key == .saved)
                .onChange(of: server) { _, value in actions.setServer(value) }
                .accessibilityLabel(MonitorLocalization.text(LiveStreamCopy.serverTitle))
                .accessibilityIdentifier("monitor.livestream.server")
        }
    }

    @ViewBuilder private var keyRow: some View {
        switch state.key {
        case .saved:
            MonitorSettingsInlineRow(title: MonitorLocalization.text(LiveStreamCopy.keyTitle)) {
                HStack(spacing: 8) {
                    Text(MonitorLocalization.text(state.keyValueText ?? "")).font(MonitorTheme.font(12, weight: .semibold))
                        .foregroundStyle(MonitorTheme.secondary)
                        .accessibilityIdentifier("monitor.livestream.key.saved")
                    MonitorSettingsActionPill(title: MonitorLocalization.text(LiveStreamCopy.remove), tint: MonitorTheme.muted, background: .clear) {
                        feedback(); confirmingRemove = true
                    }
                    .disabled(state.isLocked)
                    .accessibilityLabel(localized("Remove the stream key"))
                    .accessibilityIdentifier("monitor.livestream.key.remove")
                }
            }
        case .absent:
            MonitorSettingsInlineRow(title: MonitorLocalization.text(LiveStreamCopy.keyTitle), stacked: true) {
                HStack(spacing: 8) {
                    SecureField(MonitorLocalization.text(LiveStreamCopy.keyPlaceholder), text: $pastedKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(MonitorTheme.font(12)).foregroundStyle(MonitorTheme.text)
                        .padding(.horizontal, 10).frame(height: 36)
                        .background(MonitorTheme.background.opacity(0.5),
                            in: RoundedRectangle(cornerRadius: MonitorTheme.radius))
                        .overlay(RoundedRectangle(cornerRadius: MonitorTheme.radius).stroke(MonitorTheme.border))
                        .accessibilityLabel(MonitorLocalization.text(LiveStreamCopy.keyTitle))
                        .accessibilityIdentifier("monitor.livestream.key")
                    PasteButton(payloadType: String.self) { strings in
                        guard let text = strings.first else { return }
                        Task { @MainActor in pastedKey = text }
                    }
                    .labelStyle(.titleOnly).buttonBorderShape(.capsule).tint(MonitorTheme.accent)
                    .accessibilityIdentifier("monitor.livestream.key.paste")
                    MonitorSettingsActionPill(title: MonitorLocalization.text(LiveStreamCopy.save)) {
                        feedback()
                        actions.saveKey(pastedKey)
                    }
                    .disabled(pastedKey.isEmpty)
                    .opacity(pastedKey.isEmpty ? 0.4 : 1)
                    .accessibilityIdentifier("monitor.livestream.key.save")
                }
                .disabled(state.isLocked)
            }
        case .unavailable:
            MonitorSettingsInlineRow(title: MonitorLocalization.text(LiveStreamCopy.keyTitle), stacked: true) {
                note(MonitorLocalization.text(state.keyUnavailableNote ?? "")).accessibilityIdentifier("monitor.livestream.key.unavailable")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(MonitorTheme.font(11)).foregroundStyle(MonitorTheme.muted)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6)
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(MonitorTheme.font(11, weight: .semibold))
            .foregroundStyle(MonitorTheme.linkHealthColor(.watch))
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6)
    }
}
#endif
