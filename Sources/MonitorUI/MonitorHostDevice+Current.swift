import MonitorPresentation
import SwiftUI

#if os(iOS) && !targetEnvironment(macCatalyst)
    import UIKit
#endif

// Not iOS-only like the rest of MonitorUI: the app shell's macOS build reads it too.
extension MonitorHostDevice {
    /// This process's device: a Mac (Catalyst or macOS), else an iPad or iPhone by idiom. Layout
    /// asks `HostDevice.current.isLargeScreen` (`MonitorHostDevice` in the native views), never
    /// the idiom itself: optimized for Mac the idiom is `.mac`, and the Mac keeps the iPad layout.
    /// A view inside a monitor screen asks `isLargeScreen(window:)` instead, so the window decides.
    @MainActor public static var current: MonitorHostDevice {
        #if targetEnvironment(macCatalyst) || os(macOS)
            return .mac
        #elseif os(iOS)
            return UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        #else
            return .iPhone
        #endif
    }

    /// The large-screen (tablet) layout for a view: its window's answer where a screen set one
    /// (`EnvironmentValues.monitorLargeScreen`), else this device's. A folding phone open, or an
    /// iPad in Split View, then follows its window and not its idiom.
    @MainActor public static func isLargeScreen(window: Bool?) -> Bool {
        window ?? current.isLargeScreen
    }
}

private struct MonitorLargeScreenKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    /// Whether the window this view draws in takes the large-screen (tablet) layout
    /// (`FieldMonitorLayout.isLargeScreen`). The monitor screen and the playback page set it from
    /// their window; nil elsewhere. Read it with `MonitorHostDevice.isLargeScreen(window:)`.
    public var monitorLargeScreen: Bool? {
        get { self[MonitorLargeScreenKey.self] }
        set { self[MonitorLargeScreenKey.self] = newValue }
    }
}
