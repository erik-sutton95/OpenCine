#if os(iOS)
import OpenCineMedia
import SwiftUI

/// Cache scope and IO stay with the host; this section owns common cache presentation.
public struct MonitorCacheSettings: View {
    private let cacheOriginals: Binding<Bool>?
    private let sizeLabel: String
    private let clearing: Bool
    private let cacheHelp: String
    private let scopeHelp: String
    private let clearHelp: String
    private let feedback: () -> Void
    private let clear: () -> Void
    private let clearSummary: String?
    private let cacheLimit: Binding<MediaCacheLimit>?
    private let limitHelp: String

    /// A nil `cacheLimit` leaves the Cache Limit row out (a host that enforces no limit).
    public init(cacheOriginals: Binding<Bool>? = nil, sizeLabel: String, clearing: Bool = false,
        cacheHelp: String = "", scopeHelp: String, clearHelp: String,
        feedback: @escaping () -> Void = {}, clear: @escaping () -> Void, clearSummary: String? = nil,
        cacheLimit: Binding<MediaCacheLimit>? = nil, limitHelp: String = MonitorCacheSettings.limitHelp) {
        self.cacheOriginals = cacheOriginals; self.sizeLabel = sizeLabel; self.clearing = clearing
        self.cacheHelp = cacheHelp; self.scopeHelp = scopeHelp; self.clearHelp = clearHelp
        self.feedback = feedback; self.clear = clear
        self.clearSummary = clearSummary
        self.cacheLimit = cacheLimit; self.limitHelp = limitHelp
    }

    /// What the Cache Limit row explains, the same on every app (Kotlin `MonitorCacheSettings`).
    public static let limitHelp =
        localized("When the cache reaches this size, the clips used longest ago are removed from this phone. Clips playing, exporting or downloading are kept, and the camera card is never touched.")
    public var body: some View {
        MonitorSettingsRowCard {
            if let cacheOriginals {
                MonitorSettingsSwitchInlineRow(title: localized("Full Resolution Caching"), help: cacheHelp,
                    showTopDivider: false, isOn: cacheOriginals.wrappedValue, feedback: feedback) {
                        cacheOriginals.wrappedValue.toggle()
                    }
            }
            MonitorSettingsInlineRow(title: localized("Local Media Cache"), help: scopeHelp,
                showTopDivider: cacheOriginals != nil) {
                MonitorSettingsValueText(value: sizeLabel)
            }
            if let cacheLimit {
                MonitorSettingsInlineRow(title: localized("Cache Limit"), help: limitHelp, stacked: true) {
                    MonitorSettingsFractionControl(options: MediaCacheLimit.choices,
                        selected: cacheLimit.wrappedValue, title: { localized("Cache limit \($0.label)") },
                        glyph: \.label) { choice in
                            guard choice != cacheLimit.wrappedValue else { return }
                            feedback(); cacheLimit.wrappedValue = choice
                        }
                        .accessibilityIdentifier("monitor.cache.limit")
                }
            }
            MonitorSettingsInlineRow(title: localized("Clear Cache"), help: clearHelp) {
                Button(action: clear) {
                    Text(clearing ? localized("Clearing…") : localized("Clear")).font(MonitorTheme.font(13, weight: .semibold))
                        .foregroundStyle(MonitorTheme.recording)
                }
                .buttonStyle(MonitorSettingsButtonStyle())
                .disabled(clearing)
            }
            if let clearSummary {
                Text(MonitorLocalization.text(clearSummary)).font(MonitorTheme.font(11.5)).foregroundStyle(MonitorTheme.muted)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("monitor.cache.result")
            }
        }
    }
}

/// App identity and protocol descriptions are content supplied by app composition.
public struct MonitorAppInformationSettings: View {
    private let theme: String
    private let protocolName: String
    private let version: String
    private let themeHelp: String
    private let protocolHelp: String
    private let versionHelp: String
    public init(theme: String, protocolName: String, version: String,
        themeHelp: String, protocolHelp: String, versionHelp: String) {
        self.theme = theme; self.protocolName = protocolName; self.version = version
        self.themeHelp = themeHelp; self.protocolHelp = protocolHelp; self.versionHelp = versionHelp
    }
    public var body: some View {
        MonitorSettingsRowCard(title: localized("App Information")) {
            MonitorSettingsInlineRow(title: localized("Theme"), help: themeHelp, showTopDivider: false) {
                MonitorSettingsValueText(value: theme)
            }
            MonitorSettingsInlineRow(title: localized("Protocol Implementation"), help: protocolHelp) {
                MonitorSettingsValueText(value: protocolName)
            }
            MonitorSettingsInlineRow(title: localized("App Version"), help: versionHelp) {
                MonitorSettingsValueText(value: version)
            }
        }
    }
}

/// Legal documents and external navigation remain app actions.
public struct MonitorProjectLegalSettings: View {
    private let sourceHelp: String
    private let termsHelp: String
    private let source: () -> Void
    private let privacy: () -> Void
    private let terms: () -> Void
    private let licenses: (() -> Void)?
    private let notice: (() -> Void)?
    public init(sourceHelp: String, termsHelp: String,
        source: @escaping () -> Void, privacy: @escaping () -> Void, terms: @escaping () -> Void,
        licenses: (() -> Void)? = nil, notice: (() -> Void)? = nil) {
        self.sourceHelp = sourceHelp; self.termsHelp = termsHelp; self.source = source
        self.privacy = privacy; self.terms = terms; self.licenses = licenses; self.notice = notice
    }
    public var body: some View {
        MonitorSettingsRowCard(title: localized("Project & Legal")) {
            row(localized("Source Code"), open: localized("Open Source Code"), help: sourceHelp, divider: false,
                action: source)
            row(localized("Privacy"), open: localized("Open Privacy Policy"),
                help: localized("What this app stores on this phone."), action: privacy)
            row(localized("Terms"), open: localized("Open Terms of Use"), help: termsHelp, action: terms)
            if let licenses {
                row(localized("Licenses"), open: localized("Open Licenses"),
                    help: localized("Apache 2.0 and third-party notices."), action: licenses)
            }
            // NOTICE names the file, so it stays as it is in every language.
            if let notice {
                row("NOTICE", open: localized("Open NOTICE"), help: localized("Attribution shipped with the app."),
                    action: notice)
            }
        }
    }
    private func row(_ title: String, open: String, help: String, divider: Bool = true,
        action: @escaping () -> Void) -> some View {
        MonitorSettingsInlineRow(title: title, help: help, showTopDivider: divider) {
            MonitorSettingsActionPill(title: localized("Open"), action: action)
                .accessibilityLabel(open)
        }
    }
}
#endif
