#if os(iOS)
import OpenCineMedia
import SwiftUI

public struct MonitorAssistHelp: View {
    private let text: String
    private let compact: Bool
    public init(_ text: String, compact: Bool = false) { self.text = text; self.compact = compact }
    public var body: some View {
        Text(MonitorLocalization.text(text)).font(MonitorTheme.font(compact ? 11 : 13)).foregroundStyle(MonitorTheme.muted)
    }
}

public struct MonitorAudioMenu: View {
    @Binding private var orientation: MonitorAudioOrientation
    @Binding private var showsDB: Bool
    private let help: String
    private let compact: Bool
    private let feedback: () -> Void
    public init(orientation: Binding<MonitorAudioOrientation>, showsDB: Binding<Bool>, help: String,
        compact: Bool = false, orientationFeedback: @escaping () -> Void = {}) {
        self._orientation = orientation; self._showsDB = showsDB; self.help = help
        self.compact = compact; self.feedback = orientationFeedback
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Orientation", bundle: .module).font(MonitorTheme.font(11, weight: .semibold))
            MonitorSegmentedControl(options: MonitorAudioOrientation.allCases, selection: $orientation,
                stacked: true, title: { $0.rawValue }, onSelectionFeedback: feedback)
                .buttonStyle(MonitorButtonStyle())
            Toggle(localized("Show dB values"), isOn: $showsDB).font(MonitorTheme.font(12)).tint(MonitorTheme.accent)
            Text(help).font(MonitorTheme.font(compact ? 11 : 12)).foregroundStyle(MonitorTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

public struct MonitorNDMenu: View {
    @Binding private var notation: MonitorNDFilterNotation
    private let title: String
    private let notationHelp: String
    private let help: String
    private let compact: Bool
    private let feedback: () -> Void
    public init(notation: Binding<MonitorNDFilterNotation>, title: String, notationHelp: String,
        help: String, compact: Bool = false, selectionFeedback: @escaping () -> Void = {}) {
        self._notation = notation; self.title = title; self.notationHelp = notationHelp
        self.help = help; self.compact = compact; self.feedback = selectionFeedback
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MonitorSettingsInlineRow(title: title, help: notationHelp, showTopDivider: false, stacked: true) {
                MonitorSegmentedControl(options: MonitorNDFilterNotation.allCases, selection: $notation,
                    compact: true, stacked: compact, title: { $0.editorLabel }, onSelectionFeedback: feedback)
                    .buttonStyle(MonitorSettingsButtonStyle())
            }
            Text(MonitorLocalization.text(help)).font(MonitorTheme.font(13)).foregroundStyle(MonitorTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

public struct MonitorMirrorMenu: View {
    @Binding private var horizontal: Bool
    @Binding private var vertical: Bool
    private let explanation: String
    private let horizontalHelp: String
    private let verticalHelp: String
    private let feedback: () -> Void
    public init(horizontal: Binding<Bool>, vertical: Binding<Bool>, explanation: String,
        horizontalHelp: String, verticalHelp: String, feedback: @escaping () -> Void = {}) {
        self._horizontal = horizontal; self._vertical = vertical; self.explanation = explanation
        self.horizontalHelp = horizontalHelp; self.verticalHelp = verticalHelp; self.feedback = feedback
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MonitorAssistHelp(explanation).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
            MonitorSettingsSwitchInlineRow(title: localized("Horizontal"), help: horizontalHelp, showTopDivider: false,
                isOn: horizontal, identifier: "mirror.horizontal", feedback: feedback) { horizontal.toggle() }
            MonitorSettingsSwitchInlineRow(title: localized("Vertical"), help: verticalHelp, isOn: vertical,
                identifier: "mirror.vertical", feedback: feedback) { vertical.toggle() }
        }
    }
}

public struct MonitorGridMenu: View {
    private let selected: Set<MonitorGridOption>
    private let fourByFour: Binding<Bool>?
    private let feedback: () -> Void
    private let onToggle: (MonitorGridOption) -> Void
    /// `fourByFour` adds the 4x4 row; without it the menu has the three line sets only.
    public init(selected: Set<MonitorGridOption>, fourByFour: Binding<Bool>? = nil, feedback: @escaping () -> Void = {},
        onToggle: @escaping (MonitorGridOption) -> Void) {
        self.selected = selected; self.fourByFour = fourByFour; self.feedback = feedback; self.onToggle = onToggle
    }
    public var body: some View {
        VStack(spacing: 0) {
            MonitorSnapshotRows(MonitorGridOption.allCases) { option in
                MonitorSettingsSwitchInlineRow(title: option.rawValue, showTopDivider: option != .thirds,
                    isOn: selected.contains(option), feedback: feedback) { onToggle(option) }
            }
            if let fourByFour {
                MonitorSettingsSwitchInlineRow(title: MonitorGridOption.fourByFourTitle, isOn: fourByFour.wrappedValue,
                    identifier: "grid.fourByFour", feedback: feedback) { fourByFour.wrappedValue.toggle() }
            }
        }
    }
}

public struct MonitorGuidesMenu: View {
    @Binding private var family: MonitorGuideFamily
    @Binding private var mask: Bool
    private let safeAreas: Binding<MonitorGuideSafeAreas>?
    private let style: Binding<MonitorGuideStyle>?
    private let selected: Set<MonitorGuideAspect>
    private let feedback: () -> Void
    private let onToggle: (MonitorGuideAspect) -> Void
    /// `safeAreas` adds the action safe and title safe rows; without it the menu has none.
    /// `style` adds the Custom ratio, the frame scale, the matte opacity and the guide opacity.
    public init(family: Binding<MonitorGuideFamily>, selected: Set<MonitorGuideAspect>, mask: Binding<Bool>,
        safeAreas: Binding<MonitorGuideSafeAreas>? = nil, style: Binding<MonitorGuideStyle>? = nil,
        feedback: @escaping () -> Void = {}, onToggle: @escaping (MonitorGuideAspect) -> Void) {
        self._family = family; self._mask = mask; self.safeAreas = safeAreas; self.style = style
        self.selected = selected; self.feedback = feedback; self.onToggle = onToggle
    }
    private var ratios: [MonitorGuideAspect] {
        MonitorGuideAspect.ratios(for: family) + (style == nil ? [] : [.custom])
    }
    public var body: some View {
        let custom = style?.wrappedValue.customRatio ?? MonitorGuideCustomRatio.standard
        VStack(alignment: .leading, spacing: 0) {
            MonitorSettingsInlineRow(title: localized("Family"), showTopDivider: false) {
                MonitorCaptureTabs(options: MonitorGuideFamily.allCases, selection: family, title: { MonitorLocalization.text($0.rawValue) }) {
                    guard $0 != family else { return }
                    feedback(); family = $0
                }
            }
            MonitorSettingsInlineRow(title: localized("Ratios"), stacked: true) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 6)], spacing: 6) {
                    MonitorSnapshotRows(ratios) { ratio in
                        Button { feedback(); onToggle(ratio) } label: {
                            MonitorGuideChoice(title: ratio.label(custom: custom), isSelected: selected.contains(ratio))
                        }.buttonStyle(MonitorSettingsButtonStyle())
                            .accessibilityAddTraits(selected.contains(ratio) ? .isSelected : [])
                            .accessibilityIdentifier("guides.ratio.\(ratio.rawValue)")
                    }
                }
            }
            if let style {
                MonitorGuideCustomRatioRow(style: style, feedback: feedback)
                MonitorGuideStepRow(title: localized("Frame scale"), help: MonitorGuideStyle.frameScaleHelp,
                    steps: MonitorGuideStyle.frameScaleSteps, identifier: "guides.frameScale",
                    value: Binding(get: { style.wrappedValue.frameScale },
                        set: { style.wrappedValue.setFrameScale($0) }), feedback: feedback)
            }
            MonitorSettingsSwitchInlineRow(title: localized("Mask outside frame"), isOn: mask, feedback: feedback) { mask.toggle() }
            if let style, mask {
                MonitorGuideStepRow(title: localized("Mask opacity"), help: MonitorGuideStyle.maskOpacityHelp,
                    steps: MonitorGuideStyle.maskOpacitySteps, identifier: "guides.maskOpacity",
                    value: Binding(get: { style.wrappedValue.maskOpacity },
                        set: { style.wrappedValue.setMaskOpacity($0) }), feedback: feedback)
            }
            if let safeAreas {
                MonitorSnapshotRows(MonitorGuideSafeAreaKind.allCases) { kind in
                    MonitorGuideSafeAreaRows(kind: kind, areas: safeAreas, feedback: feedback)
                }
            }
            if let style {
                MonitorGuideStepRow(title: localized("Guide opacity"), help: MonitorGuideStyle.opacityHelp,
                    steps: MonitorGuideStyle.opacitySteps, identifier: "guides.opacity",
                    value: Binding(get: { style.wrappedValue.opacity },
                        set: { style.wrappedValue.setOpacity($0) }), feedback: feedback)
            }
        }
    }
}

/// One of the guide style's stepped percentages as a segmented row.
private struct MonitorGuideStepRow: View {
    let title: String
    let help: String
    let steps: [Int]
    let identifier: String
    @Binding var value: Int
    let feedback: () -> Void
    var body: some View {
        MonitorSettingsInlineRow(title: title, help: help, stacked: true) {
            MonitorSegmentedControl(options: steps, selection: $value, compact: true,
                title: { MonitorGuideStyle.label($0) }, onSelectionFeedback: feedback)
                .buttonStyle(MonitorSettingsButtonStyle())
                .accessibilityIdentifier(identifier)
        }
    }
}

/// The custom ratio, typed as w:h or a decimal. A value off the scale is refused and the field
/// returns to the current ratio.
private struct MonitorGuideCustomRatioRow: View {
    @Binding var style: MonitorGuideStyle
    let feedback: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        MonitorSettingsInlineRow(title: localized("Custom ratio"), help: MonitorGuideCustomRatio.help) {
            TextField(MonitorGuideCustomRatio.label(style.customRatio), text: $text)
                .font(MonitorTheme.font(13, weight: .semibold)).multilineTextAlignment(.trailing)
                .keyboardType(.numbersAndPunctuation).submitLabel(.done).focused($focused)
                .frame(maxWidth: 96).accessibilityLabel(localized("Custom ratio"))
                .accessibilityIdentifier("guides.customRatio")
                .onAppear { text = MonitorGuideCustomRatio.label(style.customRatio) }
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
        }
    }
    private func commit() {
        if let ratio = MonitorGuideCustomRatio.parse(text), ratio != style.customRatio {
            feedback(); style.setCustomRatio(ratio)
        }
        text = MonitorGuideCustomRatio.label(style.customRatio)
    }
}

/// One safe area's switch and, while it is on, its size.
private struct MonitorGuideSafeAreaRows: View {
    let kind: MonitorGuideSafeAreaKind
    @Binding var areas: MonitorGuideSafeAreas
    let feedback: () -> Void
    var body: some View {
        let isOn = areas.isOn(kind)
        let label = MonitorGuideSafeAreas.label(areas.percent(kind))
        let sizeTitle = kind == .action ? localized("Action safe size") : localized("Title safe size")
        MonitorSettingsSwitchInlineRow(title: kind.title, help: kind.help, isOn: isOn,
            identifier: "guides.safeArea.\(kind.rawValue)", feedback: feedback) { areas.set(kind, on: !isOn) }
        if isOn {
            MonitorSettingsInlineRow(title: sizeTitle, help: MonitorGuideSafeAreas.sizeHelp, stacked: true) {
                VStack(alignment: .trailing, spacing: 6) {
                    Text(MonitorLocalization.text(label)).font(MonitorTheme.font(13, weight: .semibold))
                        .accessibilityIdentifier("guides.safeArea.\(kind.rawValue).percent")
                    Slider(value: Binding(get: { Double(areas.percent(kind)) },
                            set: { areas.set(kind, percent: Int($0.rounded())) }),
                        in: Double(MonitorGuideSafeAreas.percentRange.lowerBound)...Double(MonitorGuideSafeAreas.percentRange.upperBound),
                        step: 1)
                        .tint(MonitorTheme.accent).accessibilityLabel(sizeTitle)
                        .accessibilityValue(label)
                }
            }
        }
    }
}

private struct MonitorGuideChoice: View {
    let title: String
    let isSelected: Bool
    var body: some View {
        Text(MonitorLocalization.text(title)).font(MonitorTheme.font(11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            .allowsTightening(true)
            .foregroundStyle(isSelected ? Color(red: 8 / 255, green: 25 / 255, blue: 31 / 255) : MonitorTheme.text)
            .padding(.horizontal, 2).frame(maxWidth: .infinity).frame(minHeight: 36)
            .background(isSelected ? MonitorTheme.accent : MonitorTheme.raised,
                in: RoundedRectangle(cornerRadius: MonitorTheme.radius))
            .overlay(RoundedRectangle(cornerRadius: MonitorTheme.radius)
                .stroke(isSelected ? MonitorTheme.accent.opacity(0.16) : MonitorTheme.border, lineWidth: 1))
    }
}

public struct MonitorDesqueezeMenu: View {
    private let selected: MonitorDesqueezePreset?
    private let custom: Bool
    @Binding private var factor: Double
    @Binding private var horizontal: Bool
    private let help: String
    private let select: (MonitorDesqueezePreset?) -> Void
    private let feedback: () -> Void
    private let persist: () -> Void
    public init(selected: MonitorDesqueezePreset?, custom: Bool, factor: Binding<Double>, horizontal: Binding<Bool>,
        help: String, selectionFeedback: @escaping () -> Void = {},
        onSelect: @escaping (MonitorDesqueezePreset?) -> Void, onFinish: @escaping () -> Void) {
        self.selected = selected; self.custom = custom; self._factor = factor; self._horizontal = horizontal
        self.help = help; self.feedback = selectionFeedback; self.select = onSelect; self.persist = onFinish
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MonitorSettingsInlineRow(title: localized("Squeeze factor"), help: help, showTopDivider: false, stacked: true) {
                // Eight presets and Custom: three rows of three.
                let options = MonitorDesqueezePreset.allCases.map(Optional.some) + [nil]
                VStack(spacing: 6) {
                    ForEach(Array(stride(from: 0, to: options.count, by: 3)), id: \.self) { start in
                        choices(Array(options[start..<min(start + 3, options.count)]))
                    }
                }
            }
            if custom {
                MonitorSettingsInlineRow(title: localized("Custom"), help: localized("Adjust from 1.00× to 2.00× in 0.01 steps."), stacked: true) {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(String(format: "%.2f×", factor))
                            .font(MonitorTheme.font(13, weight: .semibold))
                            .accessibilityIdentifier("desqueeze.factor")
                        Slider(value: $factor, in: MonitorAnamorphicDesqueeze.factorRange,
                            step: MonitorAnamorphicDesqueeze.factorStep) { if !$0 { persist() } }
                            .tint(MonitorTheme.accent).accessibilityLabel(localized("Custom squeeze factor"))
                            .accessibilityValue(String(format: "%.2f×", factor))
                    }
                }
            }
            MonitorSettingsInlineRow(title: localized("Direction"), help: localized("Choose the squeeze direction of your lens or adapter."), stacked: true) {
                MonitorSegmentedControl(options: [true, false], selection: $horizontal, stacked: true,
                    title: { $0 ? localized("Horizontal") : localized("Vertical") }, onSelectionFeedback: feedback)
                    .buttonStyle(MonitorSettingsButtonStyle())
            }
        }.onDisappear(perform: persist)
    }
    private func choices(_ options: [MonitorDesqueezePreset?]) -> some View {
        MonitorSegmentedControl(options: options, selection: Binding(get: { selected }, set: { select($0) }),
            stacked: true, title: { $0?.rawValue ?? localized("Custom") }, onSelectionFeedback: feedback)
            .buttonStyle(MonitorSettingsButtonStyle())
    }
}
#endif
