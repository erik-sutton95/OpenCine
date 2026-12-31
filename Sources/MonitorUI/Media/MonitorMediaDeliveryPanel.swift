#if os(iOS)
    import MonitorPresentation
    import SwiftUI
    import UIKit

    /// The complete delivery card, on one page in the order an operator decides: where it goes,
    /// how it looks, how much of it is kept, and last the file itself. Only a destination's small
    /// artwork slot is supplied by its host.
    public struct MonitorMediaDeliveryPanel<DestinationIcon: View>: View {
        private let value: MonitorMediaDeliveryValue
        private let maxCardHeight: CGFloat
        private let action: (MonitorMediaDeliveryValue.Action) -> Void
        private let destinationIcon: (String) -> DestinationIcon
        @Environment(\.monitorLargeScreen) private var largeScreen
        @State private var detailsOpen = false
        public init(
            value: MonitorMediaDeliveryValue, maxCardHeight: CGFloat = 520,
            action: @escaping (MonitorMediaDeliveryValue.Action) -> Void,
            @ViewBuilder destinationIcon: @escaping (String) -> DestinationIcon
        ) {
            self.value = value
            self.maxCardHeight = maxCardHeight
            self.action = action
            self.destinationIcon = destinationIcon
        }
        public var body: some View {
            let column = MonitorHostDevice.isLargeScreen(window: largeScreen) ? 620.0 : 460.0
            Group {
                if maxCardHeight < Self.shortCard {
                    ViewThatFits(in: .horizontal) {
                        // A phone on its side: the clip's settings beside where it goes, not below it.
                        wideCard.frame(minWidth: 600, idealWidth: 600, maxWidth: 760)
                        card(scrolling: true).frame(maxWidth: column)
                    }
                } else {
                    ViewThatFits(in: .vertical) {
                        card(scrolling: false)
                        card(scrolling: true)
                    }
                    .frame(maxWidth: column)
                }
            }
            .frame(maxHeight: maxCardHeight, alignment: .bottom)
        }
        private static var shortCard: CGFloat { 420 }
        private var wideCard: some View {
            VStack(alignment: .leading, spacing: 0) {
                header
                HStack(alignment: .top, spacing: 20) {
                    VStack(spacing: 0) {
                        sections("monitor.share.destinationScroll") { destinationSections; upcomingLine }
                        if let footer = value.footer { footerView(footer).padding(.top, 12) }
                    }
                    if value.export != nil {
                        sections("monitor.share.optionsScroll") { exportSections }
                    }
                }
            }
            .padding(16)
            .monitorGlass(in: RoundedRectangle(cornerRadius: 16), density: .delivery)
        }
        private func sections(_ identifier: String, @ViewBuilder _ content: () -> some View) -> some View {
            ScrollView { VStack(alignment: .leading, spacing: 18, content: content).sectionColumn() }
                .accessibilityIdentifier(identifier).monitorScrollFade().frame(maxWidth: .infinity)
        }
        private func card(scrolling: Bool) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                header
                if scrolling {
                    ScrollView { mainColumn }
                        .accessibilityIdentifier("monitor.share.optionsScroll").monitorScrollFade()
                } else {
                    mainColumn.fixedSize(horizontal: false, vertical: true)
                }
                if let footer = value.footer { footerView(footer).padding(.top, 12) }
            }
            .padding(16)
            .monitorGlass(in: RoundedRectangle(cornerRadius: 16), density: .delivery)
        }
        private var header: some View {
            HStack(spacing: 10) {
                Label {
                    Text("Share", bundle: .module)
                } icon: {
                    MonitorIcon.share.frame(width: 13, height: 13)
                }
                .font(MonitorTheme.font(14, weight: .bold)).kerning(1).textCase(.uppercase)
                .foregroundStyle(MonitorTheme.text)
                Text(value.selectionLabel).font(MonitorTheme.font(12)).foregroundStyle(MonitorTheme.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    action(.close)
                } label: {
                    MonitorIcon.x.frame(width: 11.4, height: 11.4).foregroundStyle(
                        MonitorTheme.text
                    )
                    .frame(width: 30, height: 30).background(MonitorTheme.surface, in: Circle())
                    .overlay(Circle().stroke(MonitorTheme.border, lineWidth: 1))
                }
                .buttonStyle(MonitorSettingsButtonStyle()).accessibilityLabel(localized("Close"))
                .accessibilityIdentifier("monitor.share.close")
            }
        }
        private var mainColumn: some View {
            VStack(alignment: .leading, spacing: 18) {
                destinationSections
                exportSections
                upcomingLine
            }
            .sectionColumn()
        }
        @ViewBuilder private var destinationSections: some View {
            ForEach(Array(value.notices.enumerated()), id: \.offset) { _, notice in
                note(notice.text, accented: notice.accented)
            }
            if !value.destinations.isEmpty { destinations }
            if let service = value.service { serviceView(service) }
            if let status = value.status {
                Text(status).font(MonitorTheme.font(12)).foregroundStyle(MonitorTheme.accent)
            }
        }
        @ViewBuilder private var exportSections: some View {
            if let export = value.export { exportView(export) }
        }
        @ViewBuilder private var upcomingLine: some View {
            if !value.upcoming.isEmpty {
                Text("Coming later: \(value.upcoming.formatted(.list(type: .and)))", bundle: .module)
                    .font(MonitorTheme.font(10)).foregroundStyle(MonitorTheme.faint)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("monitor.share.upcoming")
            }
        }
        private var destinations: some View {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader(localized("SEND TO"))
                HStack(alignment: .top, spacing: 7) {
                    ForEach(value.destinations) { destination in
                        Button {
                            action(.destination(destination.id))
                        } label: {
                            VStack(spacing: 7) {
                                destinationIcon(destination.id).frame(width: 20, height: 20)
                                Text(destination.title).font(MonitorTheme.font(12, weight: .semibold))
                                    .foregroundStyle(
                                        destination.enabled ? MonitorTheme.text : MonitorTheme.faint
                                    )
                                    .lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .frame(maxWidth: .infinity).padding(.horizontal, 6).padding(.vertical, 11)
                            .deliveryOptionPlate(selected: destination.selected)
                        }
                        .buttonStyle(MonitorSettingsButtonStyle()).disabled(!destination.enabled)
                        .accessibilityLabel(destination.title).accessibilityHint(destination.subtitle)
                        .accessibilityAddTraits(destination.selected ? [.isSelected] : [])
                        .accessibilityIdentifier("monitor.share.destination.\(destination.id)")
                    }
                }
                // A service section right below says more than its destination's own line.
                if value.service == nil {
                    ForEach(value.destinations.filter { $0.selected && $0.enabled }) { note($0.subtitle) }
                }
                ForEach(value.destinations.filter { !$0.enabled }) { destination in
                    note("\(destination.title): \(destination.subtitle)")
                }
            }
        }
        @ViewBuilder private func serviceView(_ service: MonitorMediaDeliveryValue.Service)
            -> some View
        {
            VStack(alignment: .leading, spacing: 10) {
                switch service {
                case .internetGate(let heading, let message, let busy, let busyTitle):
                    sectionHeader(heading)
                    Text(message).font(MonitorTheme.font(13)).foregroundStyle(MonitorTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if busy {
                        busyLabel(busyTitle, size: 13)
                    } else {
                        Button {
                            action(.hopToInternet)
                        } label: {
                            Label {
                                Text("Hop to internet", bundle: .module)
                            } icon: {
                                MonitorIcon.wifiOff.frame(width: 16, height: 16)
                            }
                            .deliveryActionLabel(enabled: true)
                        }.buttonStyle(MonitorSettingsButtonStyle())
                    }
                case .projects(
                    let heading, let help, let signInNotice, let loading, let error, let choices,
                    let selectedID, let allowsCreation, _):
                    HStack(spacing: 4) {
                        sectionHeader(heading)
                        MonitorSettingsHelpBadge(text: help)
                    }
                    if let signInNotice {
                        Text(signInNotice).font(MonitorTheme.font(12)).foregroundStyle(
                            MonitorTheme.muted)
                    }
                    if loading {
                        busyLabel(localized("Loading projects…"), size: 12)
                    } else if let error {
                        Text(error).font(MonitorTheme.font(12)).foregroundStyle(MonitorTheme.accent)
                        Button(localized("Retry")) { action(.retryProjects) }.font(
                            MonitorTheme.font(13, weight: .semibold)
                        )
                        .foregroundStyle(MonitorTheme.accent)
                    } else if let choices {
                        Menu {
                            if choices.isEmpty { Button(localized("No projects")) {}.disabled(true) }
                            ForEach(choices) { choice in
                                Button {
                                    action(.selection(.project, choice.id))
                                } label: {
                                    if choice.id == selectedID {
                                        Label {
                                            Text(choice.label)
                                        } icon: {
                                            MonitorIcon.check
                                        }
                                    } else {
                                        Text(choice.label)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                MonitorIcon.folder.frame(width: 14, height: 14).foregroundStyle(
                                    MonitorTheme.muted)
                                Text(
                                    service.selectedProjectLabel ?? localized("Select a project")
                                )
                                .font(MonitorTheme.font(13, weight: .semibold))
                                .foregroundStyle(
                                    service.selectedProjectLabel != nil
                                        ? MonitorTheme.text : MonitorTheme.muted
                                ).lineLimit(1)
                                Spacer()
                                MonitorIcon.chevronsUpDown.frame(width: 11, height: 11)
                                    .foregroundStyle(MonitorTheme.muted)
                            }.padding(.horizontal, 12).padding(.vertical, 10).deliveryOptionPlate()
                        }.buttonStyle(MonitorSettingsButtonStyle()).monitorMenuStyle()
                        if allowsCreation {
                            Button {
                                action(.createProject)
                            } label: {
                                HStack(spacing: 10) {
                                    MonitorIcon.circlePlus.frame(width: 16, height: 16)
                                        .foregroundStyle(MonitorTheme.accent)
                                    Text("Create new project", bundle: .module).font(
                                        MonitorTheme.font(13, weight: .semibold)
                                    ).foregroundStyle(MonitorTheme.text)
                                    Spacer()
                                }.padding(.horizontal, 12).padding(.vertical, 10)
                                    .deliveryOptionPlate()
                            }.buttonStyle(MonitorSettingsButtonStyle())
                        }
                    }
                }
            }
        }
        private func exportView(_ export: MonitorMediaDeliveryValue.Export) -> some View {
            VStack(alignment: .leading, spacing: 18) {
                if let look = export.look {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader(localized("LOOK"))
                        selectionRow(look, selection: .look)
                        ForEach(export.lookNotes, id: \.self) { note($0) }
                        if let choices = export.outputCurve {
                            selectionRow(choices, selection: .outputCurve).padding(12).deliveryOptionPlate()
                        }
                        if let toggle = export.bakeExposure { toggleRow(toggle, option: .bakeExposure) }
                    }
                }
                if export.quality != nil || export.unchanged != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader(localized("QUALITY"))
                        if let quality = export.quality { selectionRow(quality, selection: .quality) }
                        if let unchanged = export.unchanged {
                            note(unchanged).accessibilityIdentifier("monitor.share.unchanged")
                        }
                    }
                }
                if let details = export.details { detailsView(details) }
            }
        }
        private func detailsView(_ details: MonitorMediaDeliveryValue.Details) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    detailsOpen.toggle()
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("File details", bundle: .module).font(MonitorTheme.font(12.5, weight: .semibold))
                                .foregroundStyle(MonitorTheme.text)
                            Text(details.summary).font(MonitorTheme.font(10.5)).foregroundStyle(MonitorTheme.muted)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        (detailsOpen ? MonitorIcon.chevronUp : MonitorIcon.chevronDown)
                            .frame(width: 12, height: 12).foregroundStyle(MonitorTheme.muted)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
                    .deliveryOptionPlate()
                }
                .buttonStyle(MonitorSettingsButtonStyle())
                .accessibilityValue(detailsOpen ? localized("Expanded") : localized("Collapsed"))
                .accessibilityIdentifier("monitor.share.details")
                if detailsOpen {
                    if let filename = details.filename {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Filename", bundle: .module).font(MonitorTheme.font(12, weight: .semibold))
                                .foregroundStyle(MonitorTheme.muted)
                            Text(filename).font(MonitorTheme.font(13)).monospacedDigit()
                                .foregroundStyle(MonitorTheme.text)
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .deliveryOptionPlate()
                    }
                    if let choices = details.format {
                        selectionRow(choices, selection: .format).padding(12).deliveryOptionPlate()
                    }
                    if let toggle = details.includeMetadata {
                        toggleRow(toggle, option: .includeMetadata)
                    }
                    if let toggle = details.reupload { toggleRow(toggle, option: .reupload) }
                }
            }
        }
        private func note(_ text: String, accented: Bool = false) -> some View {
            Text(text).font(MonitorTheme.font(11))
                .foregroundStyle(accented ? MonitorTheme.accent : MonitorTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        private func toggleRow(
            _ toggle: MonitorMediaDeliveryValue.Toggle, option: MonitorMediaDeliveryValue.Option
        ) -> some View {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(MonitorLocalization.text(toggle.title)).font(MonitorTheme.font(12.5, weight: .semibold))
                        .foregroundStyle(toggle.enabled ? MonitorTheme.text : MonitorTheme.faint)
                    Text(MonitorLocalization.text(toggle.help)).font(MonitorTheme.font(10.5)).foregroundStyle(
                        MonitorTheme.muted
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Toggle(
                    "", isOn: Binding(get: { toggle.isOn }, set: { action(.option(option, $0)) })
                )
                .labelsHidden().accessibilityLabel(MonitorLocalization.text(toggle.title)).tint(MonitorTheme.accent)
                .scaleEffect(0.75).frame(width: 38, height: 44)
            }.padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 10)
                .deliveryOptionPlate()
                .disabled(!toggle.enabled).opacity(toggle.enabled ? 1 : 0.55)
        }
        private func selectionRow(
            _ choices: MonitorMediaDeliveryValue.Choices,
            selection: MonitorMediaDeliveryValue.Selection
        ) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                if !choices.title.isEmpty {
                    Text(MonitorLocalization.text(choices.title)).font(MonitorTheme.font(12.5, weight: .semibold))
                        .foregroundStyle(MonitorTheme.text)
                }
                MonitorSegmentedControl(
                    options: choices.options.map { Optional($0.id) },
                    selection: Binding<String?>(
                        get: { choices.selectedID },
                        set: {
                            if let id = $0 { action(.selection(selection, id)) }
                        }), stacked: true,
                    title: { id in choices.options.first { $0.id == id }?.label ?? "" },
                    isEnabled: { id in choices.options.first { $0.id == id }?.enabled ?? true }
                )
                .buttonStyle(MonitorSettingsButtonStyle())
                if let help = choices.help { note(help) }
            }
        }
        private func footerView(_ footer: MonitorMediaDeliveryValue.Footer) -> some View {
            VStack(spacing: 10) {
                if let summary = footer.summary {
                    Text(summary).accessibilityIdentifier("monitor.share.summary").font(
                        MonitorTheme.font(9.5)
                    )
                    .monospacedDigit().foregroundStyle(MonitorTheme.muted).frame(
                        maxWidth: .infinity, alignment: .leading)
                }
                Button {
                    action(.begin)
                } label: {
                    Text(footer.actionTitle == "Share"
                        ? String(localized: "share.delivery.title", defaultValue: "Share", bundle: .module)
                        : MonitorLocalization.text(footer.actionTitle)).deliveryActionLabel(enabled: footer.enabled)
                }
                .buttonStyle(MonitorSettingsButtonStyle()).disabled(!footer.enabled)
                .accessibilityIdentifier("monitor.share.begin")
            }
        }
        private func sectionHeader(_ title: String) -> some View {
            Text(MonitorLocalization.text(title)).font(MonitorTheme.font(11, weight: .bold)).monospacedDigit().kerning(0.6)
                .foregroundStyle(MonitorTheme.faint)
        }
        private func busyLabel(_ title: String, size: CGFloat) -> some View {
            HStack(spacing: 8) {
                ProgressView().tint(MonitorTheme.accent)
                Text(MonitorLocalization.text(title)).font(MonitorTheme.font(size)).foregroundStyle(MonitorTheme.muted)
            }
        }
    }

    extension View {
        fileprivate func sectionColumn() -> some View {
            frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
        }
        fileprivate func deliveryOptionPlate(selected: Bool = false) -> some View {
            background(
                selected ? MonitorTheme.accent.opacity(0.18) : MonitorTheme.border.opacity(0.35),
                in: RoundedRectangle(cornerRadius: MonitorTheme.radius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MonitorTheme.radius, style: .continuous)
                    .strokeBorder(MonitorTheme.accent.opacity(selected ? 0.6 : 0), lineWidth: 1))
        }
        fileprivate func deliveryActionLabel(enabled: Bool) -> some View {
            font(MonitorTheme.font(15, weight: .semibold)).foregroundStyle(
                enabled ? MonitorTheme.text : MonitorTheme.faint
            )
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(
                enabled ? MonitorTheme.accent.opacity(0.22) : MonitorTheme.border.opacity(0.25),
                in: RoundedRectangle(cornerRadius: MonitorTheme.radius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MonitorTheme.radius, style: .continuous)
                    .strokeBorder(
                        enabled
                            ? MonitorTheme.accent.opacity(0.55) : MonitorTheme.border.opacity(0.35),
                        lineWidth: 1))
        }
    }

    public struct MonitorMediaDeliveryProgress<DestinationIcon: View>: View {
        private let value: MonitorMediaDeliveryProgressValue
        private let onCancel: (() -> Void)?
        private let onExpand: (() -> Void)?
        private let destinationIcon: DestinationIcon

        public init(
            value: MonitorMediaDeliveryProgressValue,
            onCancel: (() -> Void)? = nil,
            onExpand: (() -> Void)? = nil,
            @ViewBuilder destinationIcon: () -> DestinationIcon
        ) {
            self.value = value
            self.onCancel = onCancel
            self.onExpand = onExpand
            self.destinationIcon = destinationIcon()
        }

        public var body: some View {
            MonitorMediaDeliveryProgressContent(
                value: value,
                onCancel: onCancel,
                onExpand: onExpand,
                destinationIcon: destinationIcon
            )
            .padding(.horizontal, 14).padding(.vertical, 10)
            .monitorGlass(in: RoundedRectangle(cornerRadius: 12), density: .delivery)
        }
    }
#endif
