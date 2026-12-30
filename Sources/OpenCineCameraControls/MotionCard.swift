#if os(iOS)
    import MonitorUI
    import SwiftUI

    /// The motion card's rows. Header, status and buttons keep their own height. The settings row
    /// takes what is left and scrolls only when it needs more, so a short tab leaves no blank area
    /// and a long one never pushes the buttons out of the card.
    struct MotionCardLayout: Layout {
        /// The tallest card. In portrait it fits between the timecode and the zoom chip, and three
        /// empty points with Loop need no scrolling.
        static let fullHeight: CGFloat = 420

        var maximumHeight: CGFloat

        private struct SettingsRow: LayoutValueKey { static let defaultValue = false }

        /// The settings give way first. They keep 44 points, so there is always a row to scroll.
        static func heights(_ rows: [(ideal: CGFloat, settings: Bool)], maximum: CGFloat) -> [CGFloat] {
            let fixed = rows.reduce(0) { $0 + ($1.settings ? 0 : $1.ideal) }
            return rows.map { $0.settings ? min($0.ideal, max(44, maximum - fixed)) : $0.ideal }
        }

        private func heights(_ subviews: Subviews, width: CGFloat?) -> [CGFloat] {
            Self.heights(
                subviews.map { ($0.sizeThatFits(.init(width: width, height: nil)).height, $0[SettingsRow.self]) },
                maximum: maximumHeight)
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
            return CGSize(width: width, height: heights(subviews, width: width).reduce(0, +))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            var y = bounds.minY
            for (subview, height) in zip(subviews, heights(subviews, width: bounds.width)) {
                subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: height))
                y += height
            }
        }

        fileprivate static func settings(_ content: some View) -> some View {
            content.layoutValue(key: SettingsRow.self, value: true)
        }
    }

    extension View {
        /// This row scrolls when the card runs out of height.
        func motionCardSettings() -> some View { MotionCardLayout.settings(self) }
    }

    /// One button of the card's action bar, the same in both tabs.
    struct MotionActionButton<Palette: LiveChromePalette>: View {
        enum Kind { case plain, primary, stop }

        let title: String
        let id: String
        var kind = Kind.plain
        var enabled = true
        let perform: () -> Void
        @Environment(\.motionControlCanInteract) private var canInteract

        var body: some View {
            Button {
                guard canInteract() else { return }
                perform()
            } label: {
                Text(title)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.monitorTapTarget)
            .foregroundStyle(kind == .primary && enabled ? Palette.background : Palette.text)
            .background(fill, in: Capsule())
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.45)
            .accessibilityIdentifier(id)
        }

        private var fill: Color {
            guard enabled else { return Palette.glassBright }
            return switch kind {
            case .plain: Palette.glassBright
            case .primary: Palette.accent
            case .stop: Palette.rec
            }
        }
    }
#endif
