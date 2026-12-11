#if os(iOS)
import MonitorPresentation
import SwiftUI

private struct TeleprompterChromeFrames: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

public extension EnvironmentValues {
    @Entry var monitorTeleprompterObstacles: [MonitorRect] = []
}

private let teleprompterSpace = "monitor.teleprompter.chrome"
private struct TeleprompterChromeContainer: ViewModifier {
    @State private var frames: [CGRect] = []
    func body(content: Content) -> some View {
        content.environment(\.monitorTeleprompterObstacles, frames.map {
            MonitorRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height)
        })
        .coordinateSpace(name: teleprompterSpace)
        .onPreferenceChange(TeleprompterChromeFrames.self) { frames = $0 }
    }
}

public extension View {
    /// Measures streaming and zoom controls in this monitor's coordinate system.
    func monitorTeleprompterChromeContainer() -> some View { modifier(TeleprompterChromeContainer()) }

    /// The reader avoids the actual bounds of this control while it is visible.
    func monitorTeleprompterObstacle(when visible: Bool) -> some View {
        background {
            if visible {
                GeometryReader { proxy in
                    Color.clear.preference(key: TeleprompterChromeFrames.self,
                        value: [proxy.frame(in: .named(teleprompterSpace))])
                }
            }
        }
    }
}
#endif
