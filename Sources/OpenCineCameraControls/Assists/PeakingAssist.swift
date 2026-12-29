#if os(iOS)
    import MonitorPresentation
    import MonitorUI
    import OpenCineAppKit
    import OpenCineCameraVocabulary
    import OpenCineMedia
    import SwiftUI

    /// Reference monitor `Peaking` operator options + long-press rows (`AssistQuickSettingsContent.peakingRows`).
    ///
    /// Three peaking controls - there is no type / style / thickness picker:
    /// * Sensitivity - 0 to 100% (``MonitorPeakingSensitivityScale``; 85% is the calibrated Med)
    /// * Color - White / Blue / Red / Green / Yellow (`Peaking.Color`)
    /// * Mono background - the picture goes black and white while peaking is on
    ///
    /// Defaults: red, 85%, colour background. The GPU compositor reads ``overlay(from:)``.
    public enum PeakingAssist {
        /// Reference monitor `peakingRows` Sensitivity help.
        public static let sensitivityHelp =
            String(localized: "Higher sensitivity catches finer edges but can get noisy on detailed scenes.", bundle: .module)
        /// Reference monitor `peakingRows` Color help.
        public static let colorHelp =
            String(localized: "Choose the edge color that stays readable over your typical scene.", bundle: .module)
        /// Mono background help.
        public static let monoBackgroundHelp =
            localized("Shows the picture in black and white while peaking is on, so the edges stand out. The LUT stays selected.")

        public typealias Color = MonitorPeakingColor
        public typealias Sensitivity = MonitorPeakingSense

        /// Palette order - White / Blue / Red / Green / Yellow.
        public static let palette: [Color] = Color.allCases
        /// Segmented-control copy in `peakingRows`.
        public static let sensitivityOptions = Sensitivity.allCases.map(\.rawValue)

        public static func overlay(from options: MonitorPeakingOptions) -> MonitorPeakingOverlaySpec
        {
            options.overlay
        }

        public static func overlay(from effects: MonitorFrameEffects) -> MonitorPeakingOverlaySpec {
            effects.peakingOverlay
        }

        public static func overlay(color: Color, sensitivity: Sensitivity)
            -> MonitorPeakingOverlaySpec
        {
            MonitorPeakingOverlaySpec(color: color, sensitivity: sensitivity)
        }

        /// Reference monitor `AssistQuickSettingsContent.peakingRows` - Sensitivity segmented + Color dots.
        @MainActor
        public static func longPressMenu<Palette: LiveChromePalette>(
            options: Binding<MonitorPeakingOptions>, palette _: Palette.Type,
            haptics: OperatorHaptics, compact: Bool = false
        ) -> PeakingLongPressMenu<Palette> {
            PeakingLongPressMenu(options: options, haptics: haptics, compact: compact)
        }

        /// Binds ``MonitorAssistState`` color / sensitivity and persists on change.
        @MainActor
        public static func longPressMenu<Looks: MonitorLookProvider, Palette: LiveChromePalette>(
            assist: MonitorAssistState<Looks>, palette: Palette.Type, haptics: OperatorHaptics,
            compact: Bool = false
        ) -> PeakingLongPressMenu<Palette> {
            longPressMenu(
                options: Binding(
                    get: { assist.peakingOptions },
                    set: {
                        assist.peakingOptions = $0
                        assist.persist()
                    }
                ),
                palette: palette, haptics: haptics, compact: compact
            )
        }

        /// Calibrated-step selection (Low / Med / High) - same-value is a no-op. Sets the step's percentage.
        @MainActor
        public static func selectSensitivity<Looks: MonitorLookProvider>(
            _ raw: String, assist: MonitorAssistState<Looks>
        ) {
            guard let level = Sensitivity(rawValue: raw),
                level.percent != assist.peakingSensitivityPercent
            else { return }
            assist.peakingSensitivity = level
            assist.persist()
        }

        /// Slider selection - clamped to 0...100; same-value is a no-op.
        @MainActor
        public static func selectSensitivity<Looks: MonitorLookProvider>(
            percent: Int, assist: MonitorAssistState<Looks>
        ) {
            let value = MonitorPeakingSensitivityScale.clamp(percent)
            guard value != assist.peakingSensitivityPercent else { return }
            assist.peakingSensitivityPercent = value
            assist.persist()
        }

        /// Mono background switch.
        @MainActor
        public static func setMonoBackground<Looks: MonitorLookProvider>(
            _ on: Bool, assist: MonitorAssistState<Looks>
        ) {
            guard on != assist.peakingMonoBackground else { return }
            assist.peakingMonoBackground = on
            assist.persist()
        }

        /// Reference monitor `peakingRows` Color tap - same-value is a no-op (`SettingsColorDots`).
        @MainActor
        public static func selectColor<Looks: MonitorLookProvider>(
            _ raw: String, assist: MonitorAssistState<Looks>
        ) {
            guard let color = Color(rawValue: raw),
                color != assist.peakingColor
            else { return }
            assist.peakingColor = color
            assist.persist()
        }

        /// Reset - red / 85% / colour background.
        @MainActor
        public static func reset<Looks: MonitorLookProvider>(_ assist: MonitorAssistState<Looks>) {
            assist.peakingOptions = .default
            assist.persist()
        }
    }

    extension MonitorFrameEffects {
        public var peakingOptions: MonitorPeakingOptions {
            get {
                MonitorPeakingOptions(
                    color: peakingColor, sensitivityPercent: peakingSensitivityPercent,
                    monoBackground: peakingMonoBackground)
            }
            set {
                peakingColor = newValue.color
                peakingSensitivityPercent = newValue.sensitivityPercent
                peakingMonoBackground = newValue.monoBackground
            }
        }
    }

    extension MonitorAssistState {
        public var peakingOptions: MonitorPeakingOptions {
            get {
                MonitorPeakingOptions(
                    color: peakingColor, sensitivityPercent: peakingSensitivityPercent,
                    monoBackground: peakingMonoBackground)
            }
            set {
                peakingColor = newValue.color
                peakingSensitivityPercent = newValue.sensitivityPercent
                peakingMonoBackground = newValue.monoBackground
            }
        }
    }

    public struct PeakingLongPressMenu<Palette: LiveChromePalette>: View {
        @Binding public var options: MonitorPeakingOptions
        public var haptics: OperatorHaptics
        public var compact: Bool = false

        public init(
            options: Binding<MonitorPeakingOptions>, haptics: OperatorHaptics, compact: Bool = false
        ) {
            _options = options
            self.haptics = haptics
            self.compact = compact
        }

        public var body: some View { assistMenu }

        public var assistMenu: MonitorPeakingMenu {
            MonitorPeakingMenu(
                options: $options,
                colors: PeakingAssist.palette.map {
                    .init(value: $0, title: $0.rawValue, color: $0.swatch(Palette.self))
                }, sensitivityHelp: PeakingAssist.sensitivityHelp,
                colorHelp: PeakingAssist.colorHelp,
                monoBackgroundHelp: PeakingAssist.monoBackgroundHelp,
                compact: compact, feedback: { haptics.selection() })
        }
    }

    // Display swatches follow the app's HDR theme; detector RGB stays portable.
    extension MonitorPeakingColor {
        public func swatch<Palette: LiveChromePalette>(_: Palette.Type) -> SwiftUI.Color {
            switch self {
            case .white: Palette.text
            case .blue: Palette.chromeColor(red: 64.0 / 255, green: 142.0 / 255, blue: 1)
            case .red: Palette.rec
            case .yellow: Palette.chromeColor(red: 1, green: 214.0 / 255, blue: 10.0 / 255)
            case .green: Palette.good
            }
        }
    }
#endif
