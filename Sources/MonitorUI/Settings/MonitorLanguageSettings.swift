#if os(iOS)
import MonitorPresentation
import SwiftUI

/// The Language card (S13-001): System Default first, then the languages the app ships, each named
/// in its own language. The host owns the choice and says, in `help`, when a change applies
/// (Compose twin: `MonitorLanguageSettings`).
public struct MonitorLanguageSettings: View {
    private let options: [AppLanguageOption]
    private let selection: AppLanguageChoice
    private let help: String?
    private let feedback: () -> Void
    private let select: (AppLanguageChoice) -> Void
    /// The row picked here, shown until the host's next selection arrives.
    @State private var picked: AppLanguageChoice?

    /// Help for a host whose language changes at the next launch (iOS).
    public static var nextLaunchHelp: String {
        String(localized: "The app uses the new language the next time it opens.", bundle: .module)
    }

    public init(options: [AppLanguageOption], selection: AppLanguageChoice, help: String? = nil,
        feedback: @escaping () -> Void = {}, select: @escaping (AppLanguageChoice) -> Void) {
        self.options = options; self.selection = selection; self.help = help
        self.feedback = feedback; self.select = select
    }

    public var body: some View {
        MonitorSettingsRowCard(title: String(localized: "Language", bundle: .module)) {
            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                row(option, first: index == 0)
            }
            if let help, !help.isEmpty {
                Text(help).font(MonitorTheme.font(10)).foregroundStyle(MonitorTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
            }
        }
    }

    private func row(_ option: AppLanguageOption, first: Bool) -> some View {
        let selected = option.choice == (picked ?? selection)
        return Button {
            guard !selected else { return }
            feedback(); picked = option.choice; select(option.choice)
        } label: {
            MonitorSettingsInlineRow(title: Self.title(option), showTopDivider: !first) {
                MonitorIcon.check.foregroundStyle(MonitorTheme.accent).frame(width: 13, height: 13)
                    .opacity(selected ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.title(option))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("monitor.settings.language.\(option.id)")
    }

    /// System Default in the interface language; a language in its own.
    static func title(_ option: AppLanguageOption) -> String {
        option.language?.endonym ?? String(localized: "System Default", bundle: .module)
    }
}
#endif
