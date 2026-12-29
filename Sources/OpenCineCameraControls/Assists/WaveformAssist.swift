#if os(iOS)
    import MonitorPresentation
    import MonitorUI
    import OpenCineAppKit
    import OpenCineCameraVocabulary
    import OpenCineMedia
    import SwiftUI
    import UIKit

    /// Reference monitor waveform operator options + `MovablePanel` (id `"wave"`).
    ///
    /// Long-press toolbar rows (`AssistQuickSettingsContent.waveformRows`):
    /// * Mode - Luma / RGB
    /// * Brightness - 0…200% (default 100; the reference monitor `/400`, so 100% = 0.25)
    /// * Safe Border Clip / Crush / Middle Gray
    ///
    /// Size is the L-corner grip or a pinch (the reference monitor dropped Small/Medium/Large; no
    /// Size slider in the popup). Scale is 0.6…1.6; a double-tap returns the automatic size.
    /// WAVE axis matches traffic lights: 0 = paper black, 100 = live-tap
    /// ceiling, 18% gray at the log paper IRE (D-Log2 = 30.50). Dotted 5 / 95
    /// are safe-border guides. Hold the panel (no drag) or long-press WAVE
    /// on the assist bar to open options.
    /// On the panel: 0.3s long-press then drag to reposition (4pt snap, 22pt haptic grid).
    /// Pinch resizes within the grip's range (#469); the body never moves while pinching.
    public enum WaveformAssist {
        public static let panelID = "wave"
        public static let baseSize = MonitorScopePanelSize.waveform
        public static let brightnessRange: ClosedRange<Int> = 0...200

        public static let brightnessHelp =
            String(localized: "Raise trace intensity when the waveform is hard to read in bright light.", bundle: .module)

        public typealias Mode = MonitorWaveformMode

        public typealias Options = MonitorWaveformOptions

        /// Reference monitor `waveformParadeBrightnessMultiplier` - 100% = former 25%.
        public static func intensity(_ brightness: Int) -> Double {
            Double(Options.clampedBrightness(brightness)) / 400
        }

        public static func panelSize(scale: Double) -> CGSize {
            MonitorScopePanelCentering.panelSize(baseSize, scale: Options.clampedScale(scale))
        }

        /// Reference monitor `AssistQuickSettingsContent.waveformRows`.
        @MainActor
        public static func longPressMenu(
            options: Binding<Options>, haptics: OperatorHaptics,
            compact: Bool = false, supportsCalibratedReferences: Bool = true,
            opacity: Binding<MonitorScopeOpacity>? = nil
        ) -> WaveformLongPressMenu {
            WaveformLongPressMenu(options: options, haptics: haptics, compact: compact, supportsCalibratedReferences: supportsCalibratedReferences,
                opacity: opacity)
        }

        /// Binds the shared waveform store. Options live off `MonitorAssistState` so
        /// parallel assist agents do not collide on that blob.
        @MainActor
        public static func longPressMenu<Looks: MonitorLookProvider>(
            assist: MonitorAssistState<Looks>, stores: AssistPanelStores, haptics: OperatorHaptics,
            compact: Bool = false, supportsCalibratedReferences: Bool = true
        ) -> WaveformLongPressMenu {
            longPressMenu(
                options: stores.waveform.optionsBinding, haptics: haptics, compact: compact, supportsCalibratedReferences: supportsCalibratedReferences,
                opacity: assist.scopeOpacityBinding)
        }

        /// Hold-without-drag on the WAVE panel, or long-press the WAVE chip.
        @MainActor
        public static func presentOptions<Looks: MonitorLookProvider>(
            anchor: CGRect, assist: MonitorAssistState<Looks>
        ) {
            assist.longPressAnchorRect = MonitorRect(anchor)
            assist.configureTool = .waveform
        }

        public static func shouldPresentOptions(translation: CGSize) -> Bool {
            MonitorWaveformAxis.shouldPresentOptions(translation: translation)
        }

        /// Direct drag + L-corner resize wrapper (the reference monitor `MovablePanel`).
        /// A hold that does not drag opens ``presentOptions``.
        @MainActor
        public static func overlay<Content: View>(
            stores: AssistPanelStores,
            haptics: OperatorHaptics,
            canvas: CGRect,
            feed: CGRect,
            chromeClearance: EdgeInsets = EdgeInsets(),
            onOpenOptions: ((CGRect) -> Void)? = nil,
            @ViewBuilder content: @escaping () -> Content
        ) -> MonitorScopeStoredPanel<Options, Content> {
            MonitorScopeStoredPanel(
                store: stores.waveform, baseSize: baseSize, canvas: canvas,
                chromeClearance: chromeClearance,
                resizeLabel: localized("Resize waveform"),
                onOpenOptions: onOpenOptions, onConfirm: { haptics.confirm() }, content: content)
        }
    }

    /// Reference monitor `AssistQuickSettingsContent.waveformRows`.
    public struct WaveformLongPressMenu: View {
        @Binding public var options: WaveformAssist.Options
        public var haptics: OperatorHaptics
        public var compact: Bool = false
        public var supportsCalibratedReferences: Bool = true
        /// The plate opacity shared by every scope (#469); nil hides the row.
        public var opacity: Binding<MonitorScopeOpacity>?

        public init(
            options: Binding<WaveformAssist.Options>, haptics: OperatorHaptics,
            compact: Bool = false, supportsCalibratedReferences: Bool = true,
            opacity: Binding<MonitorScopeOpacity>? = nil
        ) {
            _options = options
            self.haptics = haptics
            self.compact = compact
            self.supportsCalibratedReferences = supportsCalibratedReferences
            self.opacity = opacity
        }
        public var body: some View { assistMenu.buttonStyle(.monitorTapTarget) }

        public var assistMenu: MonitorScopeTraceMenu<WaveformAssist.Mode> {
            MonitorScopeTraceMenu(
                modes: WaveformAssist.Mode.allCases, mode: $options.mode,
                brightness: Binding(
                    get: { options.brightness },
                    set: {
                        let next = WaveformAssist.Options.clampedBrightness($0)
                        guard next != options.brightness else { return }
                        haptics.selection()
                        options.brightness = next
                    }), guides: $options.guides, title: { $0.rawValue },
                brightnessHelp: WaveformAssist.brightnessHelp,
                brightnessRange: WaveformAssist.brightnessRange,
                compact: compact,
                modeFeedback: {
                    haptics.selection()
                }, guideFeedback: { haptics.selection() }, supportsCalibratedReferences: supportsCalibratedReferences,
                opacity: opacity)
        }
    }
#endif
