#if os(iOS)
    import SwiftUI

    private struct MonitorZoomRulerOpenKey: EnvironmentKey {
        static let defaultValue = false
    }

    extension EnvironmentValues {
        /// True while the zoom ruler is open: the timecode block, the joystick cluster and the
        /// Go live control step aside until it closes. Set by the live screen.
        public var monitorZoomRulerOpen: Bool {
            get { self[MonitorZoomRulerOpenKey.self] }
            set { self[MonitorZoomRulerOpenKey.self] = newValue }
        }
    }

    private struct MonitorHiddenWhileZoom: ViewModifier {
        let hidden: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func body(content: Content) -> some View {
            let faded =
                content
                .opacity(hidden ? 0 : 1)
                .allowsHitTesting(!hidden)
                .animation(MonitorMotion.dim(reduceMotion), value: hidden)

            // A visible container's accessibilityHidden(false) overrides its descendants,
            // exposing painted header text and telemetry hidden by the motion editor.
            // Enable only the hide, keeping the view mounted as the ruler opens and closes.
            if #available(iOS 18.0, *) {
                faded.accessibilityHidden(true, isEnabled: hidden)
            } else {
                faded.accessibilityHidden(hidden)
            }
        }
    }

    extension View {
        /// Fades the view out and ignores touches while the zoom ruler is open; it stays mounted,
        /// so its state comes back unchanged when the ruler closes. Apply it inside any
        /// additional accessibility gate on the same control, such as a picker covering it.
        public func monitorHiddenWhileZoom(_ hidden: Bool) -> some View {
            modifier(MonitorHiddenWhileZoom(hidden: hidden))
        }
    }
#endif
