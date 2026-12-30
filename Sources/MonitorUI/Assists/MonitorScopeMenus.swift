#if os(iOS)
import SwiftUI

/// Scope tuning owns the rows and controls; the host supplies current values and feedback.
public struct MonitorScopeTraceMenu<Mode: Hashable>: View {
    private let modes: [Mode]
    @Binding private var mode: Mode
    @Binding private var brightness: Int
    @Binding private var guides: MonitorScopeGuides
    private let title: (Mode) -> String
    private let brightnessHelp: String
    private let brightnessRange: ClosedRange<Int>
    private let compact: Bool
    private let modeFeedback: () -> Void
    private let guideFeedback: () -> Void
    private let supportsCalibratedReferences: Bool
    /// The plate opacity shared by every scope (#469); nil hides the row.
    private let opacity: Binding<MonitorScopeOpacity>?
    public init(modes: [Mode], mode: Binding<Mode>, brightness: Binding<Int>,
        guides: Binding<MonitorScopeGuides>, title: @escaping (Mode) -> String,
        brightnessHelp: String, brightnessRange: ClosedRange<Int> = 0...200,
        compact: Bool = false, modeFeedback: @escaping () -> Void = {},
        guideFeedback: @escaping () -> Void = {}, supportsCalibratedReferences: Bool = true,
        opacity: Binding<MonitorScopeOpacity>? = nil) {
        self.modes = modes; self._mode = mode; self._brightness = brightness; self._guides = guides
        self.title = title; self.brightnessHelp = brightnessHelp; self.brightnessRange = brightnessRange
        self.compact = compact; self.modeFeedback = modeFeedback; self.guideFeedback = guideFeedback
        self.supportsCalibratedReferences = supportsCalibratedReferences
        self.opacity = opacity
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MonitorInspectorCard {
                MonitorSettingsInlineRow(title: localized("Mode"), showTopDivider: false, stacked: compact) {
                    MonitorSegmentedControl(options: modes, selection: $mode, compact: compact,
                        stacked: compact, title: title, onSelectionFeedback: modeFeedback)
                }
                MonitorSettingsInlineRow(title: localized("Brightness"), help: brightnessHelp, stacked: compact) {
                    MonitorSettingsPercentSlider(value: $brightness, range: brightnessRange)
                }
                if let opacity {
                    MonitorScopeOpacityRow(opacity: opacity, compact: compact, feedback: modeFeedback)
                }
            }
            if supportsCalibratedReferences { MonitorInspectorCard(localized("Guide lines")) {
                MonitorScopeGuideRows(guides: $guides, compact: compact, showTopDivider: false,
                    feedback: guideFeedback)
            } } else {
                Text("Encoded code percentage. Source calibration unavailable.", bundle: .module)
                    .font(MonitorTheme.font(11)).foregroundStyle(MonitorTheme.faint)
            }
        }
    }
}

public struct MonitorVectorscopeMenu: View {
    @Binding private var zoom: MonitorVectorscopeZoom
    @Binding private var brightness: Int
    private let zoomHelp: String
    private let brightnessHelp: String
    private let brightnessRange: ClosedRange<Int>
    private let compact: Bool
    private let zoomFeedback: () -> Void
    /// The plate opacity shared by every scope (#469); nil hides the row.
    private let opacity: Binding<MonitorScopeOpacity>?
    public init(zoom: Binding<MonitorVectorscopeZoom>, brightness: Binding<Int>, zoomHelp: String,
        brightnessHelp: String, brightnessRange: ClosedRange<Int> = 0...200,
        compact: Bool = false, zoomFeedback: @escaping () -> Void = {},
        opacity: Binding<MonitorScopeOpacity>? = nil) {
        self._zoom = zoom; self._brightness = brightness; self.zoomHelp = zoomHelp
        self.brightnessHelp = brightnessHelp; self.brightnessRange = brightnessRange
        self.compact = compact; self.zoomFeedback = zoomFeedback; self.opacity = opacity
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MonitorSettingsInlineRow(title: localized("Trace Zoom"), help: zoomHelp, showTopDivider: false, stacked: compact) {
                MonitorSegmentedControl(options: MonitorVectorscopeZoom.allCases, selection: $zoom,
                    compact: compact, stacked: compact, title: { $0.rawValue }, onSelectionFeedback: zoomFeedback)
            }
            MonitorSettingsInlineRow(title: localized("Brightness"), help: brightnessHelp, stacked: compact) {
                MonitorSettingsPercentSlider(value: $brightness, range: brightnessRange)
            }
            if let opacity {
                MonitorScopeOpacityRow(opacity: opacity, compact: compact, feedback: zoomFeedback)
            }
        }
    }
}

/// The calibrated guide switches the waveform, parade and histogram share (#469).
public struct MonitorScopeGuideRows: View {
    @Binding private var guides: MonitorScopeGuides
    private let compact: Bool
    private let showTopDivider: Bool
    private let feedback: () -> Void
    public init(guides: Binding<MonitorScopeGuides>, compact: Bool = false,
        showTopDivider: Bool = true, feedback: @escaping () -> Void = {}) {
        self._guides = guides; self.compact = compact; self.showTopDivider = showTopDivider
        self.feedback = feedback
    }
    public var body: some View {
        MonitorSettingsSwitchInlineRow(title: localized("Safe clip"), showTopDivider: showTopDivider,
            stacked: compact, isOn: guides.clip, feedback: feedback) { guides.clip.toggle() }
        MonitorSettingsSwitchInlineRow(title: localized("Safe crush"), stacked: compact,
            isOn: guides.crush, feedback: feedback) { guides.crush.toggle() }
        MonitorSettingsSwitchInlineRow(title: localized("Middle gray"), stacked: compact,
            isOn: guides.middle, feedback: feedback) { guides.middle.toggle() }
    }
}

/// The scope plate's opacity, one setting for every scope panel (#469).
public struct MonitorScopeOpacityRow: View {
    @Binding private var opacity: MonitorScopeOpacity
    private let compact: Bool
    private let showTopDivider: Bool
    private let feedback: () -> Void
    public static let help =
        localized("Fades the scope's glass plate so the picture shows through. Traces stay at full strength. One setting for every scope.")
    public init(opacity: Binding<MonitorScopeOpacity>, compact: Bool = false,
        showTopDivider: Bool = true, feedback: @escaping () -> Void = {}) {
        self._opacity = opacity; self.compact = compact; self.showTopDivider = showTopDivider
        self.feedback = feedback
    }
    public var body: some View {
        MonitorSettingsInlineRow(title: localized("Opacity"), help: Self.help, showTopDivider: showTopDivider,
            stacked: compact) {
            MonitorSegmentedControl(options: MonitorScopeOpacity.allCases, selection: $opacity,
                compact: compact, stacked: compact, title: { $0.label }, onSelectionFeedback: feedback)
        }
    }
}
#endif
