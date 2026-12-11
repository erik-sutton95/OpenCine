#if os(iOS)
    import MonitorPresentation
    import SwiftUI
    import UIKit

    extension MonitorGlassDensity {
        public var tint: Color { MonitorTheme.color(tintRGB) }

        /// Public UIKit fallback includes a dark tint (measured white-side
        /// attenuation about 0.345 on iOS 26). Compensate that contribution,
        /// keeping its full-strength blur. Black-side lift and radius remain
        /// OS-defined; only the injected passive-image path is reference-exact.
        fileprivate var fallbackTintOpacity: Double {
            self == .recording ? 0 : max(0, (overlayOpacity - 0.345) / (1 - 0.345))
        }

        fileprivate var hairline: Double {
            switch self {
            case .compact, .expanded: 0
            case .information: 0.07
            case .delivery: 0.08
            case .zoom, .scope: 0.09
            case .recording: 0.16
            }
        }
    }

    struct MonitorGlassSurface<S: Shape>: ViewModifier {
        var shape: S
        var density: MonitorGlassDensity
        var reduceTransparencyOverride: Bool?
        /// The plate's opacity (#469 scope opacity): blur and tint fade together. 1 is unchanged.
        var opacity: Double
        init(shape: S, density: MonitorGlassDensity, reduceTransparencyOverride: Bool? = nil,
            opacity: Double = 1) {
            self.shape = shape
            self.density = density
            self.reduceTransparencyOverride = reduceTransparencyOverride
            self.opacity = opacity
        }

        func body(content: Content) -> some View {
            content.background {
                MonitorGlassBackground(
                    shape: shape, density: density,
                    reduceTransparencyOverride: reduceTransparencyOverride, opacity: opacity)
            }
            .overlay {
                if density.hairline > 0 {
                    shape.stroke(Color.white.opacity(density.hairline), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    /// Only this leaf consumes the changing passive image. Foreground labels,
    /// gesture hosts and shadows do not observe backdrop refreshes.
    private struct MonitorGlassBackground<S: Shape>: View {
        let shape: S
        let density: MonitorGlassDensity
        let reduceTransparencyOverride: Bool?
        let opacity: Double
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        @Environment(\.monitorBackdrop) private var injected
        @Environment(\.monitorBackdropSource) private var source

        private var backdrop: MonitorBackdropEnvironment {
            guard let source else { return injected }
            return MonitorBackdropEnvironment(snapshot: source.snapshot, frame: source.frame)
        }
        @Environment(\.monitorPresentationIsVisible) private var isVisible

        var body: some View {
            if isVisible {
                if reduceTransparencyOverride ?? reduceTransparency {
                    shape.fill(faded ? reduceTransparencyFill.opacity(plateOpacity) : reduceTransparencyFill)
                } else if let snapshot = backdrop.snapshot, let image = snapshot.image(for: density)
                {
                    // Layer-backed image, positioned and clipped by the render
                    // server. A Canvas here re-rasterized every glass panel on
                    // the CPU at the backdrop rate (25 Hz while live).
                    GeometryReader { proxy in
                        let frame = proxy.frame(in: .global)
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .frame(width: backdrop.frame.width, height: backdrop.frame.height)
                            .offset(
                                x: backdrop.frame.minX - frame.minX,
                                y: backdrop.frame.minY - frame.minY)
                            .frame(
                                width: proxy.size.width, height: proxy.size.height,
                                alignment: .topLeading)
                    }
                    .overlay(density.tint.opacity(density.overlayOpacity))
                    .clipShape(shape)
                    .modifier(MonitorPlateFade(opacity: plateOpacity, composited: true))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                } else {
                    // Public compositor fallback when no passive source exists.
                    // Its radius/saturation/tint are OS-defined approximations.
                    // Never fade the blur itself and leak sharp video through it, except
                    // when the operator picks a scope opacity under 100% (#469): then the
                    // plate fades as asked. The compositor view is not composited offscreen.
                    MonitorCompositorBackdrop()
                        .overlay(density.tint.opacity(density.fallbackTintOpacity))
                        .clipShape(shape)
                        .modifier(MonitorPlateFade(opacity: plateOpacity, composited: false))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }

        private var plateOpacity: Double { min(1, max(0, opacity)) }
        private var faded: Bool { plateOpacity < 1 }

        private var reduceTransparencyFill: Color {
            switch density {
            case .scope: density.tint
            default: MonitorTheme.canvas
            }
        }
    }

    /// Fades a whole plate by the operator's scope opacity. At 1 the plate is left untouched,
    /// so a full-strength plate renders exactly as before.
    private struct MonitorPlateFade: ViewModifier {
        let opacity: Double
        /// Blur and tint fade as one layer (the passive image); the live compositor view
        /// cannot be flattened offscreen, so its parts fade alike instead.
        let composited: Bool
        @ViewBuilder func body(content: Content) -> some View {
            if opacity >= 1 {
                content
            } else if composited {
                content.compositingGroup().opacity(opacity)
            } else {
                content.opacity(opacity)
            }
        }
    }

    private struct MonitorCompositorBackdrop: UIViewRepresentable {
        func makeUIView(context: Context) -> UIVisualEffectView {
            let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
            view.isUserInteractionEnabled = false
            return view
        }

        func updateUIView(_ view: UIVisualEffectView, context: Context) {}
    }

    extension View {
        /// `opacity` fades the plate (blur and tint together) for a scope panel's operator
        /// opacity (#469); content drawn on the plate keeps full strength. 1 is unchanged.
        public func monitorGlass(
            in shape: some Shape, density: MonitorGlassDensity = .compact, opacity: Double = 1
        ) -> some View {
            modifier(MonitorGlassSurface(shape: shape, density: density, opacity: opacity))
        }
    }
#endif
