#if os(iOS)
import OpenCineMedia
import SwiftUI

public struct MonitorHistogramMenu: View {
    @Binding private var trafficLights: Bool
    @Binding private var compensation: MonitorCrushClipCompensation
    private let trafficHelp: String
    private let compensationHelp: String
    private let compact: Bool
    private let trafficFeedback: () -> Void
    /// The calibration bands' switches, the waveform's guide rows (#469); nil hides them.
    private let guides: Binding<MonitorScopeGuides>?
    /// The plate opacity shared by every scope (#469); nil hides the row.
    private let opacity: Binding<MonitorScopeOpacity>?
    public init(trafficLights: Binding<Bool>, compensation: Binding<MonitorCrushClipCompensation>,
        trafficHelp: String, compensationHelp: String, compact: Bool = false,
        trafficFeedback: @escaping () -> Void = {}, guides: Binding<MonitorScopeGuides>? = nil,
        opacity: Binding<MonitorScopeOpacity>? = nil) {
        self._trafficLights = trafficLights; self._compensation = compensation
        self.trafficHelp = trafficHelp; self.compensationHelp = compensationHelp
        self.compact = compact; self.trafficFeedback = trafficFeedback
        self.guides = guides; self.opacity = opacity
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MonitorSettingsSwitchInlineRow(title: localized("Traffic Lights"), help: trafficHelp,
                showTopDivider: false, stacked: compact, isOn: trafficLights,
                feedback: trafficFeedback) { trafficLights.toggle() }
            MonitorCrushClipMenu(compensation: $compensation, help: compensationHelp, compact: compact)
            if let guides {
                MonitorScopeGuideRows(guides: guides, compact: compact, feedback: trafficFeedback)
            }
            if let opacity {
                MonitorScopeOpacityRow(opacity: opacity, compact: compact, feedback: trafficFeedback)
            }
        }
    }
}

public struct MonitorCrushClipMenu: View {
    @Binding private var compensation: MonitorCrushClipCompensation
    private let help: String
    private let compact: Bool
    private let showTopDivider: Bool
    /// LIGHTS only: lamps, posts or both (#470); nil hides the row.
    private let display: Binding<MonitorTrafficLightsDisplay>?
    public init(compensation: Binding<MonitorCrushClipCompensation>, help: String,
        compact: Bool = false, showTopDivider: Bool = true,
        display: Binding<MonitorTrafficLightsDisplay>? = nil) {
        self._compensation = compensation; self.help = help
        self.compact = compact; self.showTopDivider = showTopDivider; self.display = display
    }
    public static let displayHelp =
        localized("Lights shows the crush and clip lamps, Posts the balance bars between them, Both shows all.")
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let display {
                MonitorSettingsInlineRow(title: localized("Show"), help: Self.displayHelp,
                    showTopDivider: showTopDivider, stacked: compact) {
                    MonitorSegmentedControl(options: MonitorTrafficLightsDisplay.allCases,
                        selection: display, compact: compact, stacked: compact, title: { mode in
                            switch mode {
                            case .lights: localized("Lights")
                            case .posts: localized("Posts")
                            case .both: localized("Both")
                            }
                        })
                        .buttonStyle(MonitorSettingsButtonStyle())
                }
            }
            MonitorSettingsInlineRow(title: localized("Crush/Clip Compensation"), help: help,
                showTopDivider: showTopDivider || display != nil, stacked: compact) {
                MonitorSettingsFractionControl(options: MonitorCrushClipCompensation.allCases,
                    selected: compensation, compact: compact, title: { $0.label },
                    glyph: { $0.compactLabel }, onSelect: { compensation = $0 })
                    .buttonStyle(MonitorSettingsButtonStyle())
            }
        }
    }
}
#endif
