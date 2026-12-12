#if os(iOS)
    import MonitorPresentation
    import MonitorUI
    import OpenCineAppKit
    import OpenCineCameraVocabulary
    import OpenCineMedia
    import SwiftUI
    import UIKit

    /// Reference monitor `AssistPanel` `.guides` body + `AspectGuideFrameView`.
    ///
    /// Long-press options:
    /// - Film / Social family tabs
    /// - Multi-select aspect chips for the active tab
    /// - Custom ratio (w:h or decimal) and frame scale
    /// - "Mask outside frame" (darkens the inverse of the union) and its opacity
    /// - Action safe and title safe, each with its own size, inside every frame line
    /// - Guide opacity for the grid, crosshair, frame lines and safe areas
    public enum GuidesAssist {
        @MainActor
        @ViewBuilder
        public static func longPressMenu<Looks: MonitorLookProvider>(
            assist: MonitorAssistState<Looks>, haptics: OperatorHaptics
        ) -> some View {
            GuidesLongPressMenu(assist: assist, haptics: haptics)
        }

        @MainActor
        @ViewBuilder
        public static func longPressMenu<Looks: MonitorLookProvider>(
            _ assist: MonitorAssistState<Looks>, haptics: OperatorHaptics
        ) -> some View {
            GuidesLongPressMenu(assist: assist, haptics: haptics)
        }

        @MainActor
        @ViewBuilder
        public static func overlay<Looks: MonitorLookProvider>(
            feed: CGRect, assist: MonitorAssistState<Looks>, fallback: MonitorGuideAspect
        ) -> some View {
            let selected = assist.selectedGuides.isEmpty ? [fallback] : assist.selectedGuides
            MonitorAspectGuideFrames(
                selectedRatios: selected,
                maskEnabled: assist.guideMask,
                feed: feed,
                safeAreas: assist.guideSafeAreas,
                primary: primary(assist),
                style: assist.guideStyle
            )
        }

        /// The taking frame, drawn solid; the other selected ratios draw dashed.
        @MainActor
        public static func primary<Looks: MonitorLookProvider>(_ assist: MonitorAssistState<Looks>)
            -> MonitorGuideAspect
        {
            MonitorGuideAspect.primary(
                last: assist.guideAspect, selected: assist.selectedGuides, custom: assist.guideStyle.customRatio)
        }

        /// The GUIDES chip badge: the ratio a tap draws ("2.39"), and how many more draw with it.
        @MainActor
        public static func chipBadge<Looks: MonitorLookProvider>(_ assist: MonitorAssistState<Looks>) -> String {
            MonitorGuideAspect.chipLabel(
                primary: primary(assist), selected: assist.selectedGuides, custom: assist.guideStyle.customRatio)
        }

        /// Reference monitor `AssistConfiguration.Guides.summaryLabel`.
        public static func summaryLabel(for selected: Set<MonitorGuideAspect>) -> String {
            if selected.count == 1 { return selected.first?.rawValue ?? "\u{2014}" }
            return selected.isEmpty ? "\u{2014}" : localized("\(String(selected.count)) ratios")
        }

        /// Centered guide geometry comes from the common monitor UI.
        public static func rectForRatio(_ feed: CGRect, _ ratio: CGFloat) -> CGRect {
            MonitorGuideGeometry.rectForRatio(feed, ratio)
        }
    }

    /// Reference monitor `AssistPanel` `case .guides` - family tabs, 5-column chips, mask row.
    private struct GuidesLongPressMenu<Looks: MonitorLookProvider>: View {
        @Bindable public var assist: MonitorAssistState<Looks>
        public var haptics: OperatorHaptics

        public init(
            assist: MonitorAssistState<Looks>, haptics: OperatorHaptics
        ) {
            _assist = Bindable(wrappedValue: assist)
            self.haptics = haptics
        }

        public var body: some View {
            MonitorGuidesMenu(
                family: Binding(
                    get: { assist.guideFamily },
                    set: {
                        assist.guideFamily = $0
                        assist.persist()
                    }), selected: assist.selectedGuides,
                mask: Binding(
                    get: { assist.guideMask },
                    set: {
                        haptics.selection()
                        assist.guideMask = $0
                        assist.persist()
                    }),
                safeAreas: Binding(
                    get: { assist.guideSafeAreas },
                    set: {
                        assist.guideSafeAreas = $0
                        assist.persist()
                    }),
                style: Binding(
                    get: { assist.guideStyle },
                    set: {
                        assist.guideStyle = $0
                        assist.persist()
                    }),
                feedback: {
                    haptics.selection()
                }, onToggle: { assist.toggleGuide($0) })
        }
    }
#endif
