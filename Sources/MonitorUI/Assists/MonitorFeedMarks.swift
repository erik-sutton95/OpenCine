#if os(iOS)
import MonitorPresentation
import OpenCineMedia
import SwiftUI

extension MonitorLocalization {
    package static func splitPosition(_ boundary: Double, vertical: Bool) -> String {
        let percent = Int((MonitorSplitComparison.clamped(boundary) * 100).rounded())
        return vertical ? localized("\(percent) percent from the left") : localized("\(percent) percent from the top")
    }
}

public typealias MonitorGuideFamily = MonitorPresentation.MonitorGuideFamily
public typealias MonitorGuideAspect = MonitorPresentation.MonitorGuideAspect
public typealias MonitorGuideMaskPolicy = MonitorPresentation.MonitorGuideMaskPolicy
public typealias MonitorGridOption = MonitorPresentation.MonitorGridOption
public typealias MonitorGuideSafeAreas = MonitorPresentation.MonitorGuideSafeAreas
public typealias MonitorGuideSafeAreaKind = MonitorPresentation.MonitorGuideSafeAreaKind
public typealias MonitorGuideStyle = MonitorPresentation.MonitorGuideStyle
public typealias MonitorGuideCustomRatio = MonitorPresentation.MonitorGuideCustomRatio

extension MonitorGuideAspect {
    public var ratio: CGFloat { CGFloat(aspectRatio) }
}

public struct MonitorGridSegment: Equatable, Sendable {
    public let from: CGPoint
    public let to: CGPoint
    public init(from: CGPoint, to: CGPoint) { self.from = from; self.to = to }
}
public enum MonitorGridGeometry {
    public static let thirdsFractions: [CGFloat] = [1.0 / 3, 2.0 / 3]
    public static let phiFractions: [CGFloat] = [0.382, 0.618]
    public static let fourByFourFractions: [CGFloat] = MonitorGridOption.fourByFourFractions.map { CGFloat($0) }
    public static func segments(
        in feed: CGRect,
        thirds: Bool,
        phi: Bool,
        diagonal: Bool,
        fourByFour: Bool = false
    ) -> [MonitorGridSegment] {
        var lines: [MonitorGridSegment] = []
        if thirds { appendFractions(feed, thirdsFractions, to: &lines) }
        if phi { appendFractions(feed, phiFractions, to: &lines) }
        if fourByFour { appendFractions(feed, fourByFourFractions, to: &lines) }
        if diagonal {
            lines.append(
                MonitorGridSegment(
                    from: CGPoint(x: feed.minX, y: feed.minY),
                    to: CGPoint(x: feed.maxX, y: feed.maxY)
                )
            )
            lines.append(
                MonitorGridSegment(
                    from: CGPoint(x: feed.maxX, y: feed.minY),
                    to: CGPoint(x: feed.minX, y: feed.maxY)
                )
            )
        }
        return lines
    }
    private static func appendFractions(
        _ feed: CGRect,
        _ fractions: [CGFloat],
        to lines: inout [MonitorGridSegment]
    ) {
        for fraction in fractions {
            let x = feed.minX + feed.width * fraction
            let y = feed.minY + feed.height * fraction
            lines.append(
                MonitorGridSegment(
                    from: CGPoint(x: x, y: feed.minY),
                    to: CGPoint(x: x, y: feed.maxY)
                )
            )
            lines.append(
                MonitorGridSegment(
                    from: CGPoint(x: feed.minX, y: y),
                    to: CGPoint(x: feed.maxX, y: y)
                )
            )
        }
    }
}
public enum MonitorGuideGeometry {
    public static func rectForRatio(_ feed: CGRect, _ ratio: CGFloat) -> CGRect {
        let width: CGFloat
        let height: CGFloat
        if feed.width / feed.height > ratio {
            height = feed.height
            width = feed.height * ratio
        } else {
            width = feed.width
            height = feed.width / ratio
        }
        return CGRect(
            x: feed.minX + (feed.width - width) / 2,
            y: feed.minY + (feed.height - height) / 2,
            width: width,
            height: height
        )
    }

    /// The centred `percent` share of a frame line (`MonitorGuideSafeAreas.inset`).
    public static func safeRect(_ frame: CGRect, percent: Int) -> CGRect {
        let rect = MonitorGuideSafeAreas.inset(
            MonitorRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height), percent: percent)
        return CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }

    /// The frame line for `aspect` in `feed` at the style's scale and custom ratio.
    public static func frameRect(_ feed: CGRect, _ aspect: MonitorGuideAspect, style: MonitorGuideStyle) -> CGRect {
        let full = rectForRatio(feed, CGFloat(aspect.aspectRatio(custom: style.customRatio)))
        let rect = style.scaled(MonitorRect(x: full.minX, y: full.minY, width: full.width, height: full.height))
        return CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }
}

public struct MonitorFeedGrid: View {
    let feed: CGRect
    var thirds = true
    var phi = false
    var diagonal = false
    var fourByFour = false
    var style = MonitorGuideStyle.standard

    public init(feed: CGRect, thirds: Bool = true, phi: Bool = false, diagonal: Bool = false,
        fourByFour: Bool = false, style: MonitorGuideStyle = .standard) {
        self.feed = feed; self.thirds = thirds; self.phi = phi; self.diagonal = diagonal
        self.fourByFour = fourByFour; self.style = style
    }
    public var body: some View {
        Path { path in
            for segment in MonitorGridGeometry.segments(
                in: feed, thirds: thirds, phi: phi, diagonal: diagonal, fourByFour: fourByFour) {
                path.move(to: segment.from); path.addLine(to: segment.to)
            }
        }
        .stroke(Color.white.opacity(style.alpha(0.22)), lineWidth: 1)
    }

}

public struct MonitorFeedCrosshair: View {
    let feed: CGRect
    var style = MonitorGuideStyle.standard

    public init(feed: CGRect, style: MonitorGuideStyle = .standard) { self.feed = feed; self.style = style }
    public var body: some View {
        ZStack {
            Rectangle().fill(Color.white.opacity(style.alpha(0.65))).frame(width: 1.4, height: 40)
            Rectangle().fill(Color.white.opacity(style.alpha(0.65))).frame(width: 40, height: 1.4)
        }
        .position(x: feed.midX, y: feed.midY)
    }
}

/// The LUT split's line and its LOG / LUT labels at the divider (`MonitorSplitComparison`). With
/// `onBoundary` a 44 pt band along the line drags it and adjusts it for VoiceOver; nothing else
/// here takes a touch. Gesture locations are in the marks' own space, so a picture turned upright
/// drags along its own axis.
public struct MonitorFeedComparisonMarks: View {
    let vertical: Bool
    let feed: CGRect

    let originalLabel: String
    let processedLabel: String
    let boundary: Double
    let onBoundary: ((Double) -> Void)?
    let onBoundaryEnded: (() -> Void)?
    public init(vertical: Bool, feed: CGRect, originalLabel: String = localized("LOG"), processedLabel: String = localized("LUT"),
        boundary: Double = MonitorSplitComparison.centered, onBoundary: ((Double) -> Void)? = nil,
        onBoundaryEnded: (() -> Void)? = nil) {
        self.vertical = vertical; self.feed = feed
        self.originalLabel = originalLabel; self.processedLabel = processedLabel
        self.boundary = boundary; self.onBoundary = onBoundary; self.onBoundaryEnded = onBoundaryEnded
    }
    private var line: CGFloat {
        let fraction = CGFloat(MonitorSplitComparison.clamped(boundary))
        return vertical ? feed.minX + feed.width * fraction : feed.minY + feed.height * fraction
    }
    public var body: some View {
        ZStack {
            ZStack {
                Rectangle()
                    .fill(Color.white.opacity(0.5))
                    .frame(width: vertical ? 1 : feed.width, height: vertical ? feed.height : 1)
                    .position(x: vertical ? line : feed.midX, y: vertical ? feed.midY : line)
                label(originalLabel)
                    .position(
                        x: vertical ? line - 16 : feed.minX + feed.width * 0.16,
                        y: vertical ? feed.minY + feed.height * 0.16 : line - 10)
                label(processedLabel)
                    .position(
                        x: vertical ? line + 16 : feed.minX + feed.width * 0.16,
                        y: vertical ? feed.minY + feed.height * 0.16 : line + 10)
            }
            .allowsHitTesting(false)
            if let onBoundary, feed.width > 0, feed.height > 0 { band(onBoundary) }
        }
        .coordinateSpace(name: Self.space)
    }

    private static let space = "monitor.comparison.marks"

    private func band(_ change: @escaping (Double) -> Void) -> some View {
        Color.clear
            .frame(width: vertical ? 44 : feed.width, height: vertical ? feed.height : 44)
            .contentShape(Rectangle())
            .position(x: vertical ? line : feed.midX, y: vertical ? feed.midY : line)
            .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
                .onChanged { value in
                    change(vertical
                        ? MonitorSplitComparison.boundary(at: value.location.x, start: feed.minX, length: feed.width)
                        : MonitorSplitComparison.boundary(at: value.location.y, start: feed.minY, length: feed.height))
                }
                .onEnded { _ in onBoundaryEnded?() })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(localized("LUT split divider"))
            .accessibilityValue(MonitorLocalization.splitPosition(boundary, vertical: vertical))
            .accessibilityIdentifier("monitor.lut.divider")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: change(MonitorSplitComparison.clamped(boundary + MonitorSplitComparison.step))
                case .decrement: change(MonitorSplitComparison.clamped(boundary - MonitorSplitComparison.step))
                @unknown default: return
                }
                onBoundaryEnded?()
            }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(MonitorTheme.font(8, weight: .semibold)).monospacedDigit()
            .kerning(0.5)
            .foregroundStyle(Color.white.opacity(0.85))
            .shadow(color: .black.opacity(0.8), radius: 1.5, y: 0.5)
    }
}

private struct GuideFrame: Identifiable {
    let ratio: MonitorGuideAspect
    let rect: CGRect
    let label: String
    /// A comparison line beside the primary (taking) frame draws dashed.
    let dashed: Bool
    var id: String { ratio.rawValue }
}

public struct MonitorAspectGuideFrames: View {
    let selectedRatios: Set<MonitorGuideAspect>
    var maskEnabled = false
    let feed: CGRect
    let maskPolicy: MonitorGuideMaskPolicy
    let safeAreas: MonitorGuideSafeAreas
    let primary: MonitorGuideAspect?
    let style: MonitorGuideStyle

    /// `safeAreas` draws action safe (dashed) and title safe (dotted) inside every frame line.
    /// `primary` is the taking frame (the last chosen ratio): it draws solid and every other
    /// selected ratio draws dashed as a comparison line. Without it every line is solid. `style`
    /// sets the opacity, the matte, the frame scale and the custom ratio.
    public init(
        selectedRatios: Set<MonitorGuideAspect>, maskEnabled: Bool = false, feed: CGRect,
        maskPolicy: MonitorGuideMaskPolicy = .union, safeAreas: MonitorGuideSafeAreas = .standard,
        primary: MonitorGuideAspect? = nil, style: MonitorGuideStyle = .standard
    ) {
        self.selectedRatios = selectedRatios; self.maskEnabled = maskEnabled; self.feed = feed
        self.maskPolicy = maskPolicy; self.safeAreas = safeAreas
        self.primary = primary; self.style = style
    }

    private var frames: [GuideFrame] {
        let comparing = primary.map(selectedRatios.contains) == true && selectedRatios.count > 1
        return selectedRatios
            .sorted { $0.aspectRatio(custom: style.customRatio) < $1.aspectRatio(custom: style.customRatio) }
            .map {
                GuideFrame(ratio: $0, rect: MonitorGuideGeometry.frameRect(feed, $0, style: style),
                    label: $0.label(custom: style.customRatio), dashed: comparing && $0 != primary)
            }
    }

    public var body: some View {
        let frames = frames
        ZStack {
            if maskEnabled, !frames.isEmpty {
                Canvas { context, _ in
                    context.fill(Path(feed), with: .color(.black.opacity(style.maskAlpha)))
                    context.blendMode = .destinationOut
                    switch maskPolicy {
                    case .union:
                        for frame in frames {
                            context.fill(Path(frame.rect), with: .color(.black))
                        }
                    case .envelope:
                        let envelope = frames.reduce(CGRect.null) { $0.union($1.rect) }
                        context.fill(Path(envelope), with: .color(.black))
                    }
                }
            }
            MonitorSnapshotRows(safeAreas.drawn) { area in
                Path { path in
                    for frame in frames { path.addRect(MonitorGuideGeometry.safeRect(frame.rect, percent: area.percent)) }
                }
                .stroke(MonitorTheme.accent.opacity(style.alpha(area.kind == .action ? 0.7 : 0.55)),
                    style: StrokeStyle(lineWidth: 1, dash: area.kind == .action ? [6, 4] : [2, 3]))
            }
            MonitorSnapshotRows(frames) { frame in
                Rectangle()
                    .stroke(MonitorTheme.accent.opacity(style.alpha(0.85)),
                        style: StrokeStyle(lineWidth: 1, dash: frame.dashed ? [8, 5] : []))
                    .frame(width: frame.rect.width, height: frame.rect.height)
                    .position(x: frame.rect.midX, y: frame.rect.midY)
                Text(frame.label)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .kerning(1.2)
                    .foregroundStyle(MonitorTheme.accent.opacity(style.alpha(1)))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(style.alpha(0.42)), in: RoundedRectangle(cornerRadius: 5))
                    .fixedSize()
                    .position(x: frame.rect.minX, y: frame.rect.minY)
                    .offset(x: 34, y: 13)
            }
        }
    }
}
#endif
