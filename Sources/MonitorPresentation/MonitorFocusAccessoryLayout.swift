/// Sizes of the optional on-picture focus accessory. The live chrome supplies them
/// (`LiveChromeMetrics.focusAccessory`); Kotlin reads `LiveChromeMetrics.FOCUS_ACCESSORY`.
public struct MonitorFocusAccessoryMetrics: Equatable, Sendable {
    /// Clearance from the picture edges, window insets, readouts and the system controls.
    public var inset: Double
    /// Clearance below the status row and the picture's top edge.
    public var topGap: Double
    public var width: Double
    /// The transport strip, and every short layout.
    public var compactHeight: Double
    public var expandedHeight: Double
    /// Less room than this keeps the compact transport instead of clipping the setup editor.
    public var minimumExpandedHeight: Double

    public init(inset: Double, topGap: Double, width: Double, compactHeight: Double,
        expandedHeight: Double, minimumExpandedHeight: Double) {
        self.inset = inset; self.topGap = topGap; self.width = width
        self.compactHeight = compactHeight; self.expandedHeight = expandedHeight
        self.minimumExpandedHeight = minimumExpandedHeight
    }
}

/// Bounds and placement for an optional on-picture focus accessory. Like a floating scope, its
/// stored centre is normalized on the full canvas, one per orientation
/// (`MonitorScopeStoredCenter`); fitting it into the current bounds never rewrites storage.
/// Kotlin mirror: `MonitorFocusAccessoryLayout` in `monitor-ui`.
public struct MonitorFocusAccessoryLayout: Equatable, Sendable {
    /// Where the accessory rests: the stored centre clamped into `bounds`, or the top trailing
    /// corner of `bounds` when nothing is stored.
    public let frame: MonitorRect
    /// Short layouts retain transport rather than clipping the setup editor.
    public let compact: Bool
    /// Picture space the accessory may move within, clear of status, readouts, system controls
    /// and window insets.
    public let bounds: MonitorRect
    /// The full canvas a stored centre is normalized against.
    public let canvas: MonitorRect

    public init(layout: FieldMonitorLayout, safeArea: MonitorSafeArea, expanded: Bool,
        metrics: MonitorFocusAccessoryMetrics, stored: MonitorScopeStoredCenter? = nil) {
        let left = max(layout.picture.x + metrics.inset, safeArea.leading + metrics.inset)
        let right = min(layout.picture.maxX - metrics.inset,
            layout.portrait
                ? layout.viewport.maxX - safeArea.trailing - metrics.inset
                : layout.settings.x - metrics.inset)
        // Portrait fit leaves too little picture height for fixed controls and setup together.
        // Expanded setup uses the surrounding letterbox; the compact strip stays on the picture.
        let portraitSetup = layout.portrait && expanded
        let statusFloor = layout.status.maxY + metrics.topGap
        let top = portraitSetup ? statusFloor : max(layout.picture.y + metrics.topGap, statusFloor)
        let pictureFloor = portraitSetup ? layout.viewport.height : layout.picture.maxY
        let floor = min(pictureFloor - metrics.inset, layout.viewport.height - safeArea.bottom - metrics.inset)
        let bottom = layout.values.height > 0 ? min(floor, layout.values.y - metrics.inset) : floor
        let available = max(0, bottom - top)
        let compact = !expanded || available < metrics.minimumExpandedHeight
        let bounds = MonitorRect(x: left, y: top, width: max(0, right - left), height: available)
        let width = min(metrics.width, bounds.width)
        let height = min(available, compact ? metrics.compactHeight : metrics.expandedHeight)
        let canvas = layout.viewport
        let resting = stored.map {
            MonitorScopePoint(x: canvas.x + $0.xFraction * canvas.width, y: canvas.y + $0.yFraction * canvas.height)
        } ?? MonitorScopePoint(x: bounds.maxX - width / 2, y: bounds.y + height / 2)
        self.compact = compact
        self.bounds = bounds
        self.canvas = canvas
        self.frame = Self.frame(centeredOn: resting, width: width, height: height, in: bounds)
    }

    /// The orientation the current canvas stores its centre under.
    public var slot: MonitorScopeCanvasSlot { .forSize(width: canvas.width, height: canvas.height) }

    /// The resting frame's centre: where a drag starts.
    public var center: MonitorScopePoint { .init(x: frame.midX, y: frame.midY) }

    /// The frame a drag at `center` shows: same size as `frame`, kept inside `bounds`.
    public func frame(center: MonitorScopePoint) -> MonitorRect {
        Self.frame(centeredOn: center, width: frame.width, height: frame.height, in: bounds)
    }

    /// What a finished drag at `center` saves for `slot`: the centre it shows, normalized on the
    /// full canvas.
    public func stored(center: MonitorScopePoint) -> MonitorScopeStoredCenter {
        let shown = frame(center: center)
        return .init(xFraction: (shown.midX - canvas.x) / max(canvas.width, 1),
            yFraction: (shown.midY - canvas.y) / max(canvas.height, 1))
    }

    private static func frame(centeredOn center: MonitorScopePoint, width: Double, height: Double,
        in bounds: MonitorRect) -> MonitorRect {
        let x = min(max(center.x - width / 2, bounds.x), max(bounds.x, bounds.maxX - width))
        let y = min(max(center.y - height / 2, bounds.y), max(bounds.y, bounds.maxY - height))
        return .init(x: x, y: y, width: width, height: height)
    }
}
