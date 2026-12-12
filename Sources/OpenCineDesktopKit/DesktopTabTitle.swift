import Foundation

/// How a camera tab reads as one native item in a module window's title bar (spec 2026-11-26,
/// section 1). The item is plain text; the selected tab alone is bordered, a single soft pill.
public enum DesktopTabTitle {
    /// The item's title. Spaces are non-breaking, so a name is never split between words. A tab
    /// worth a glance (live, connecting, failed or stopped) leads with a dot; stopped also offers
    /// Restart.
    public static func title(for tab: DockTab) -> String {
        var text = tab.displayName
        if tab.statusDot != nil { text = "\u{25CF} " + text }
        if tab.state == .stopped { text += " \u{00B7} Restart" }
        return text.replacingOccurrences(of: " ", with: noBreak)
    }

    /// The tooltip and spoken description: the name and what the tab is doing.
    public static func help(for tab: DockTab) -> String {
        switch tab.state {
        case .live: "\(tab.displayName), live"
        case .connecting: "\(tab.displayName), connecting"
        case .failed: "\(tab.displayName), failed"
        case .stopped: "\(tab.displayName), stopped. Restart."
        case .idle: "\(tab.displayName), no camera connected"
        }
    }

    static let noBreak = "\u{00A0}"
}
