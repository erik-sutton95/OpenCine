#if os(iOS)
    import MonitorPresentation
    import SwiftUI

    /// Actual title and value supplied by the controls inside a common drawer.
    public struct MonitorCapturePanelHeaderValues: Equatable, Sendable {
        public let title: String
        public let subtitle: String

        public init(title: String, subtitle: String) {
            self.title = title
            self.subtitle = subtitle
        }
    }

    private struct MonitorCapturePanelHeaderPreferenceKey: PreferenceKey {
        static var defaultValue: MonitorCapturePanelHeaderValues? { nil }

        static func reduce(
            value: inout MonitorCapturePanelHeaderValues?,
            nextValue: () -> MonitorCapturePanelHeaderValues?
        ) {
            if let next = nextValue() { value = next }
        }
    }

    public extension View {
        /// Reports controls metadata to the containing drawer's single header.
        func monitorCapturePanelHeader(title: String, subtitle: String) -> some View {
            preference(key: MonitorCapturePanelHeaderPreferenceKey.self,
                value: MonitorCapturePanelHeaderValues(title: title, subtitle: subtitle))
        }
    }

    /// The camera-independent capture drawer. Details keep a close control and
    /// grabber; compact hold shows the same glass and dial without accessories.
    public struct MonitorCapturePanel<Content: View>: View {
        private let title: String
        private let subtitle: String
        private let maximumHeight: CGFloat
        private let topPadding: CGFloat
        private let bottomPadding: CGFloat
        private let topCornerRadius: CGFloat
        private let bottomCornerRadius: CGFloat
        private let kind: MonitorCapturePopupKind
        private let edge: MonitorCapturePopupEdge
        private let close: () -> Void
        private let content: Content
        @State private var contentHeight: CGFloat = 86
        @State private var revealed = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.monitorHDRChromeGain) private var hdrGain

        public init(
            title: String, subtitle: String, maximumHeight: CGFloat = .infinity,
            bottomPadding: CGFloat = 12, topPadding: CGFloat = 11,
            topCornerRadius: CGFloat = 16, bottomCornerRadius: CGFloat = 0,
            kind: MonitorCapturePopupKind = .details,
            edge: MonitorCapturePopupEdge = .bottom, close: @escaping () -> Void,
            @ViewBuilder content: () -> Content
        ) {
            self.title = title
            self.subtitle = subtitle
            self.maximumHeight = maximumHeight
            self.topPadding = topPadding
            self.bottomPadding = bottomPadding
            self.topCornerRadius = topCornerRadius
            self.bottomCornerRadius = bottomCornerRadius
            self.kind = kind
            self.edge = edge
            self.close = close
            self.content = content()
        }

        public var body: some View {
            let headerHeight = CGFloat(MonitorCapturePopupChrome.headerHeight)
            let stackSpacing = CGFloat(MonitorCapturePopupChrome.stackSpacing)
            let footer: CGFloat =
                kind == .compact
                ? CGFloat(
                    MonitorCapturePopupChrome.compactBottomPadding(topPadding: Double(topPadding)))
                : max(CGFloat(12), bottomPadding)
            let available = max(
                CGFloat(0), maximumHeight - topPadding - headerHeight - stackSpacing - footer)
            let showsGrabber = MonitorCapturePopupChrome.showsGrabber(kind: kind, edge: edge)
            VStack(spacing: stackSpacing) {
                Color.clear.frame(height: headerHeight).accessibilityHidden(true)
                ScrollView(.vertical, showsIndicators: false) {
                    content
                        .frame(maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            contentHeight = $0
                        }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDisabled(contentHeight <= available)
                .monitorScrollFade()
                .frame(height: min(contentHeight, available))
            }
            .overlayPreferenceValue(MonitorCapturePanelHeaderPreferenceKey.self, alignment: .top) { values in
                let title = MonitorLocalization.text(values?.title ?? self.title)
                let subtitle = MonitorLocalization.text(values?.subtitle ?? self.subtitle)
                HStack(alignment: .center, spacing: 9) {
                    Text(title).font(MonitorTheme.font(9, weight: .semibold))
                        .tracking(1.8).foregroundStyle(MonitorTheme.edrText(gain: hdrGain))
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    if subtitle.isEmpty || subtitle == title {
                        Spacer(minLength: 0)
                    } else {
                        Text(subtitle.uppercased()).font(MonitorTheme.font(8.5))
                            .tracking(1.19).foregroundStyle(MonitorTheme.edrFaint(gain: hdrGain))
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel(subtitle)
                    }
                    if kind.showsClose {
                        Button(action: close) {
                            MonitorIcon.x.frame(width: 13, height: 13)
                                .foregroundStyle(MonitorTheme.edrMuted(gain: hdrGain))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(MonitorButtonStyle())
                        .padding(-11)
                        .accessibilityLabel(localized("Close"))
                        .accessibilityIdentifier("monitor.capture.close")
                    }
                }
                .frame(height: headerHeight)
            }
            .transformPreference(MonitorCapturePanelHeaderPreferenceKey.self) { $0 = nil }
            .padding(.horizontal, 14)
            .padding(.top, topPadding)
            .padding(.bottom, footer)
            .overlay(alignment: .bottom) {
                if showsGrabber {
                    Capsule().fill(Color.white.opacity(0.28)).frame(width: 36, height: 4)
                        .padding(.bottom, 5).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .monitorGlass(
                in: UnevenRoundedRectangle(
                    topLeadingRadius: topCornerRadius, bottomLeadingRadius: bottomCornerRadius,
                    bottomTrailingRadius: bottomCornerRadius, topTrailingRadius: topCornerRadius),
                density: .expanded
            )
            .scaleEffect(
                x: 1, y: revealed || reduceMotion ? 1 : 0.22,
                anchor: edge == .top ? .top : .bottom
            )
            .opacity(revealed || reduceMotion ? 1 : 0.5)
            .onAppear {
                withAnimation(
                    MonitorMotion.curve(
                        MonitorMotion.easeOutCubic, duration: MonitorMotion.morphDuration,
                        reduceMotion: reduceMotion)
                ) { revealed = true }
            }
        }
    }

    /// Camera, capture and recording categories share one joined tab strip.
    public struct MonitorCaptureTabs<Value: Hashable>: View {
        private let snapshot: [MonitorCaptureTabRow]
        private let vertical: Bool
        private let minLength: CGFloat

        public init(
            options: [Value], selection: Value?, title: (Value) -> String,
            identifier: (Value) -> String = { _ in "" },
            accessibilityValue: (Value) -> String = { _ in "" },
            vertical: Bool = false, minLength: CGFloat = 0,
            select: @escaping (Value) -> Void
        ) {
            self.vertical = vertical
            self.minLength = minLength
            // The child body may run after camera telemetry has changed the
            // host's labels. Freeze projections alongside their option indices.
            snapshot = options.enumerated().map { index, option in
                MonitorCaptureTabRow(
                    id: index, title: title(option), selected: selection == option,
                    identifier: identifier(option), accessibilityValue: accessibilityValue(option),
                    action: { select(option) })
            }
        }

        var rows: ForEach<[MonitorCaptureTabRow], Int, MonitorCaptureTabButton> {
            Self.renderRows(snapshot)
        }

        nonisolated static func renderRows(_ rows: [MonitorCaptureTabRow])
            -> ForEach<[MonitorCaptureTabRow], Int, MonitorCaptureTabButton>
        {
            ForEach(rows, id: \.id) { row in MonitorCaptureTabButton(row: row) }
        }

        public var body: some View {
            MonitorTabStrip(vertical: vertical, minLength: minLength) { rows }
        }
    }

    struct MonitorCaptureTabRow: Sendable {
        let id: Int
        let title: String
        let selected: Bool
        var identifier: String = ""
        var accessibilityValue: String = ""
        let action: @MainActor @Sendable () -> Void
    }

    struct MonitorCaptureTabButton: View {
        nonisolated let row: MonitorCaptureTabRow
        nonisolated init(row: MonitorCaptureTabRow) { self.row = row }

        var body: some View {
            Button(action: row.action) {
                Text(MonitorLocalization.text(row.title).uppercased())
                    .font(MonitorTheme.font(11, weight: .semibold)).tracking(0.44)
                    .foregroundStyle(row.selected ? MonitorTheme.accent : MonitorTheme.muted)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 44)
                    .monitorTabSurface(selected: row.selected, separator: row.id > 0)
            }
            .buttonStyle(MonitorTabButtonStyle())
            .accessibilityLabel(MonitorLocalization.text(row.title))
            .accessibilityIdentifier(row.identifier)
            .accessibilityValue(row.accessibilityValue)
            .accessibilityAddTraits(row.selected ? .isSelected : [])
        }
    }

    public struct MonitorCaptureToggle: View {
        private let title: String
        private let help: String
        private let helpColor: Color?
        @Binding private var isOn: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        public init(_ title: String, help: String, helpColor: Color? = nil, isOn: Binding<Bool>) {
            self.title = title
            self.help = help
            self.helpColor = helpColor
            _isOn = isOn
        }

        public var body: some View {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(MonitorLocalization.text(title)).font(MonitorTheme.font(11.5, weight: .semibold))
                        .foregroundStyle(MonitorTheme.text)
                    Text(MonitorLocalization.text(help)).font(MonitorTheme.font(9.5)).lineSpacing(2)
                        .foregroundStyle(helpColor ?? MonitorTheme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle(MonitorLocalization.text(title), isOn: $isOn).labelsHidden()
                    .toggleStyle(
                        CaptureSwitchStyle(
                            label: title, animation: reduceMotion ? nil : .easeOut(duration: 0.16))
                    )
                    .accessibilityLabel(MonitorLocalization.text(title))
                    .accessibilityHint(MonitorLocalization.text(help))
            }
            .padding(.top, 9)
            .overlay(alignment: .top) { Color.white.opacity(0.08).frame(height: 1) }
        }
    }

    /// A whole-number setting under a capture drum (a shot count): the same row as
    /// `MonitorCaptureToggle`, with decrease and increase buttons around the value.
    public struct MonitorCaptureStepper: View {
        private let title: String
        private let help: String
        private let value: Int
        private let range: ClosedRange<Int>
        private let onStep: (Int) -> Void

        /// `onStep` receives the next value, already inside `range`.
        public init(
            _ title: String, help: String, value: Int, range: ClosedRange<Int>,
            onStep: @escaping (Int) -> Void
        ) {
            self.title = title
            self.help = help
            self.value = value
            self.range = range
            self.onStep = onStep
        }

        public var body: some View {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(MonitorLocalization.text(title)).font(MonitorTheme.font(11.5, weight: .semibold))
                        .foregroundStyle(MonitorTheme.text)
                    Text(MonitorLocalization.text(help)).font(MonitorTheme.font(9.5)).lineSpacing(2)
                        .foregroundStyle(MonitorTheme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                step("\u{2212}", to: value - 1, description: localized("Decrease \(title)"))
                Text("\(value)", bundle: .module).font(MonitorTheme.font(15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(MonitorTheme.text).frame(minWidth: 24)
                    .accessibilityHidden(true)
                step("+", to: value + 1, description: localized("Increase \(title)"))
            }
            .padding(.top, 9)
            .overlay(alignment: .top) { Color.white.opacity(0.08).frame(height: 1) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(MonitorLocalization.text(title))
            .accessibilityValue("\(value)")
        }

        private func step(_ glyph: String, to next: Int, description: String) -> some View {
            let enabled = range.contains(next)
            return Button {
                if enabled { onStep(next) }
            } label: {
                Text(glyph).font(MonitorTheme.font(15, weight: .semibold))
                    .foregroundStyle(enabled ? MonitorTheme.accent : MonitorTheme.faint)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(MonitorButtonStyle())
            .disabled(!enabled)
            .accessibilityLabel(MonitorLocalization.text(description))
        }
    }

    private struct CaptureSwitchStyle: ToggleStyle {
        let label: String
        let animation: Animation?
        func makeBody(configuration: Configuration) -> some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                Capsule().fill(configuration.isOn ? MonitorTheme.accent : Color.white.opacity(0.28))
                    .frame(width: 38, height: 22)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 18, height: 18).padding(2)
                    }
                    .animation(animation, value: configuration.isOn)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(MonitorButtonStyle())
            .accessibilityLabel(label)
            .accessibilityValue(configuration.isOn ? localized("On") : localized("Off"))
            .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
        }
    }
#endif
