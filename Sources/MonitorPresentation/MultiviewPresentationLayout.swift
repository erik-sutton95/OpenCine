import Foundation

/// Persistent camera slots (four unless the stage has more) and the approved Multiview chrome.
/// Layout changes move the existing picture hosts; they never create another camera or decoder.
public struct MultiviewPresentationLayout: Equatable, Sendable {
    public enum Arrangement: Sendable, CaseIterable {
        case grid, centerStage, sideBySide, grid3x2, grid4x2

        /// How many slots the arrangement shows for a stage of `slots`. A tiled arrangement
        /// hides the slots past it; Center stage and 4 × 2 (which adds rows) show every slot.
        public func capacity(slots: Int) -> Int {
            let slots = max(1, slots)
            return switch self {
            case .grid: min(4, slots)
            case .sideBySide: min(2, slots)
            case .grid3x2: min(6, slots)
            case .grid4x2, .centerStage: slots
            }
        }

        /// Columns and rows of a tiled arrangement; nil for Center stage. Portrait turns the
        /// landscape grid on its side (2 × 2 keeps its single column of four feeds).
        func cells(slots: Int, portrait: Bool) -> (columns: Int, rows: Int)? {
            let slots = max(1, slots)
            switch (self, portrait) {
            case (.centerStage, _): return nil
            case (.grid, false): return (2, 2)
            case (.grid, true): return (1, 4)
            case (.sideBySide, false): return (2, 1)
            case (.sideBySide, true): return (1, 2)
            case (.grid3x2, false): return (3, 2)
            case (.grid3x2, true): return (2, 3)
            case (.grid4x2, false): return (4, max(2, (slots + 3) / 4))
            case (.grid4x2, true): return (2, max(4, (slots + 1) / 2))
            }
        }
    }
    public let tiles: [MonitorRect]
    public let sessionControls: MonitorRect
    public let readouts: MonitorRect
    public let assists: MonitorRect
    public let network: MonitorRect
    public let secondaryViewport: MonitorRect?
    public let secondaryIndices: [Int]
    public let readoutsOverlay: Bool
    public let display: MonitorRect
    public let record: MonitorRect
    public let portrait: Bool
    public let tablet: Bool
    public let controlCellSize: Double
    public let sessionControlsHorizontal: Bool
    /// Landscape stages mount Live View's horizontal View Assist palette.
    public let assistsHorizontal: Bool
    /// Grid tiles carry the selected camera's values as a small row above the footer.
    public static let gridReadoutHeight = 24.0

    /// `safeArea` must be the window's physical insets (MonitorUI `monitorWindowGeometry`),
    /// not a `GeometryReader` under `ignoresSafeArea()`, which reports zero: zero reads as a
    /// phone without a cutout and puts the layout toggle and the strip under a landscape island.
    ///
    /// - Parameters:
    ///   - slots: the stage's camera slots; `tiles` has one rectangle per slot.
    ///   - order: the slot shown at each position (the operator's drag order); anything but a
    ///     permutation of the slots means slot order. A slot past the arrangement's capacity
    ///     gets an empty rectangle.
    public init(
        width: Double, height: Double, safeArea: MonitorSafeArea = .init(),
        arrangement: Arrangement, selected: Int, topControlInset: Double = 0,
        slots: Int = 4, order: [Int] = []
    ) {
        let slots = max(1, slots)
        let order = Self.positions(order, slots: slots)
        let w = max(1, width.isFinite ? width : 1)
        let h = max(1, height.isFinite ? height : 1)
        let inset = max(0, topControlInset.isFinite ? topControlInset : 0)
        portrait = h > w
        tablet = FieldMonitorLayout.isLargeScreen(width: w, height: h)
        let banded = tablet && !portrait
        let cell = MonitorSystemButtonMetrics.side(tablet: tablet)
        controlCellSize = cell
        sessionControlsHorizontal = true
        assistsHorizontal = !portrait

        // System controls belong to Live View's native geometry, not to the
        // movable assist toolbar. In particular, Record never follows a cutout.
        let live = FieldMonitorLayout(
            width: w, height: h, safeArea: safeArea, topControlInset: inset)
        record = live.record
        // Landscape Center stage reserves the far-right column for the feed strip,
        // so DISP moves beside Record on its row instead of stacking above it.
        display =
            !portrait && arrangement == .centerStage
            ? .init(
                x: live.record.x - 8 - live.display.width,
                y: live.record.midY - live.display.width / 2,
                width: live.display.width, height: live.display.width)
            : live.display

        let cutout = max(0, max(safeArea.leading, safeArea.trailing))
        let headerTop = (portrait || banded ? max(0, safeArea.top) : 0) + 12 + inset
        // Portrait Exit and Wi-Fi share the native button size in the top-left
        // corner, at Live View's portrait corner row (beside the island on
        // phones). Landscape Exit is exactly Live View's Lock rectangle, with
        // Wi-Fi under it in both arrangements.
        let portraitTop = min(live.gauges.y, headerTop)
        sessionControls =
            portrait
            ? .init(x: live.lock.x, y: portraitTop, width: live.lock.width, height: live.lock.height)
            : live.lock
        network =
            portrait
            ? .init(
                x: sessionControls.maxX + 8, y: portraitTop,
                width: live.settings.width, height: live.settings.height)
            : .init(
                x: sessionControls.midX - live.settings.width / 2,
                y: sessionControls.maxY + 8,
                width: live.settings.width, height: live.settings.height)

        let toolWidth = cell + 8
        let toolHeight = cell * 4 + 44
        let toolX = w - 14 - (live.settings.width + toolWidth) / 2
        let stageTop = portrait ? sessionControls.maxY + 10 : sessionControls.y
        let selectedIndex = min(slots - 1, max(0, selected))
        var result = [MonitorRect](repeating: .init(), count: slots)
        var stripViewport: MonitorRect?
        var stripIndices: [Int] = []
        readoutsOverlay = !portrait || arrangement != .centerStage
        let cells = arrangement.cells(slots: slots, portrait: portrait)
        let shown = Array(order.prefix(arrangement.capacity(slots: slots)))
        // A tiled stage carries the selected camera's values in its tile; a hidden selection
        // (the stage keeps it visible) falls back to the first position.
        let valuesSlot = shown.contains(selectedIndex) ? selectedIndex : order[0]
        // Side by side keeps both feeds 16:9, so neither picture sits in a band.
        let widescreen = arrangement == .sideBySide

        if portrait {
            let tileWidth = max(1, toolX - 6 - 15)
            let gap = 9.0
            if let cells {
                // Full-width feeds; the collapsible palette mirrors DISP across
                // Record (same gap, same row bottom) and grows upward over them.
                // The feeds reach down to Record and the collapsed palette; the
                // selected camera's values sit inside its tile.
                let paletteBottom = display.maxY
                let paletteX = record.maxX + (record.x - display.maxX)
                let collapsedTop = paletteBottom - (cell + 35)
                let stageBottom = max(stageTop + 1, min(record.y, collapsedTop) - 12)
                let frames = Self.tiled(
                    cells, count: shown.count,
                    in: .init(
                        x: 15, y: stageTop, width: max(1, w - 30),
                        height: stageBottom - stageTop),
                    gap: gap, widescreen: widescreen)
                for (position, slot) in shown.enumerated() { result[slot] = frames[position] }
                let tile = result[valuesSlot]
                readouts = .init(
                    x: tile.x, y: max(tile.y, tile.maxY - 8 - Self.gridReadoutHeight),
                    width: tile.width, height: Self.gridReadoutHeight)
                let paletteHeight = max(1, min(toolHeight, paletteBottom - stageTop))
                assists = .init(
                    x: paletteX, y: paletteBottom - paletteHeight, width: toolWidth,
                    height: paletteHeight)
            } else {
                // The main camera's readouts sit directly under its picture;
                // the secondary feeds and the fixed tool column fill the rest
                // down to the system row. Short, resized windows must still
                // leave room for reachable secondary feeds and all four tools.
                let stageBottom = max(stageTop + 1, min(record.y, display.y) - 12)
                let lowerHeight = max((tablet ? 52.0 : 44.0) * 4 + 17, 3 * 44 + 2 * gap)
                let rows = Double(max(1, slots - 1))
                let mainHeight = max(
                    1, min((w - 30) * 9 / 16, stageBottom - stageTop - 57 - lowerHeight))
                let mainWidth = mainHeight * 16 / 9
                result[selectedIndex] = .init(
                    x: (w - mainWidth) / 2, y: stageTop, width: mainWidth, height: mainHeight)
                readouts = .init(
                    x: 18, y: stageTop + mainHeight + 8, width: max(1, w - 36), height: 37)
                let stripTop = readouts.maxY + 12
                let tileHeight = max(1, (stageBottom - stripTop - (rows - 1) * gap) / rows)
                for (row, index) in order.filter({ $0 != selectedIndex }).enumerated() {
                    result[index] = .init(
                        x: 15, y: stripTop + Double(row) * (tileHeight + gap),
                        width: tileWidth, height: tileHeight)
                }
                // A plain column, not the collapsible palette: it spans the
                // secondary feeds exactly, top of the first to bottom of the last.
                assists = .init(
                    x: toolX, y: stripTop, width: toolWidth,
                    height: max(1, stageBottom - stripTop))
            }
        } else if arrangement == .centerStage {
            // Live View's landscape View Assist slot, collapsed at the lower left.
            // Like Live View, the palette floats over the main picture.
            assists = live.assists
            let stageLeft = max(cutout + 8, sessionControls.maxX + 8)
            // The main picture keeps the cutout reserve on both edges so a half
            // turn does not move it; the strip takes the room to the trailing margin.
            let reservedRight = w - max(18, cutout + 8)
            let stageRight = w - max(18, max(0, safeArea.trailing) + 8)
            let gap = banded ? 18.0 : 12.0
            let minimumThumb = max(
                1, min(banded ? 200 : 140, (reservedRight - stageLeft - gap) * 0.26))
            let floor = h - max(0, safeArea.bottom) - 12
            let mainWidth = max(
                1, min((floor - stageTop) * 16 / 9, reservedRight - minimumThumb - gap - stageLeft))
            let main = MonitorRect(
                x: stageLeft, y: stageTop, width: mainWidth, height: mainWidth * 9 / 16)
            result[selectedIndex] = main
            let thumbWidth = max(1, stageRight - main.maxX - gap)
            let thumbHeight = thumbWidth * 9 / 16
            let stripBottom = max(stageTop + 44, min(display.y, record.y) - 8)
            stripViewport = .init(
                x: main.maxX + gap, y: stageTop,
                width: thumbWidth, height: stripBottom - stageTop)
            stripIndices = order.filter { $0 != selectedIndex }
            let stripGap = banded ? 14.0 : 9.0
            for (row, index) in stripIndices.enumerated() {
                result[index] = .init(
                    x: main.maxX + gap,
                    y: stageTop + Double(row) * (thumbHeight + stripGap),
                    width: thumbWidth, height: thumbHeight)
            }
            // Camera values start past the palette, as Live View's value row does.
            let readoutsLeft = max(main.x, assists.maxX + 6)
            readouts = .init(
                x: readoutsLeft, y: max(main.y, main.maxY - 45),
                width: max(0, main.maxX - readoutsLeft), height: 37)
        } else {
            // Same chrome as landscape Center stage (Wi-Fi under Exit, the
            // palette at the lower left, the selected camera's values inside
            // its tile); only DISP keeps Live View's slot above Record.
            assists = live.assists
            let stageLeft = max(banded ? 28.0 : cutout + 8, sessionControls.maxX + 8)
            let stageRight = min(
                w - (banded ? 28.0 : max(18, cutout + 8)), min(display.x, record.x) - 8)
            let stageBottom =
                banded ? min(h - 111, display.y - 12) : h - max(0, safeArea.bottom) - 12
            let stageWidth = max(1, stageRight - stageLeft)
            let stageHeight = max(1, stageBottom - stageTop)
            let gap = banded ? 14.0 : 12.0
            let frames = Self.tiled(
                cells ?? (2, 2), count: shown.count,
                in: .init(x: stageLeft, y: stageTop, width: stageWidth, height: stageHeight),
                gap: gap, widescreen: widescreen)
            for (position, slot) in shown.enumerated() { result[slot] = frames[position] }
            let tile = result[valuesSlot]
            let rowHeight = Self.gridReadoutHeight
            let rowY = max(tile.y, tile.maxY - 8 - rowHeight)
            let underPalette =
                assists.maxX > tile.x && assists.y < rowY + rowHeight && assists.maxY > rowY
            let readoutsLeft = underPalette ? max(tile.x, assists.maxX + 6) : tile.x
            readouts = .init(
                x: readoutsLeft, y: rowY, width: max(0, tile.maxX - readoutsLeft),
                height: rowHeight)
        }
        secondaryViewport = stripViewport
        secondaryIndices = stripIndices
        tiles = result
    }

    /// The slot at each position: `order` when it is a permutation of the slots, else slot order.
    public static func positions(_ order: [Int], slots: Int) -> [Int] {
        let slots = max(1, slots)
        return order.count == slots && Set(order) == Set(0..<slots) ? order : Array(0..<slots)
    }

    /// Where a tile's picture lies: inside `tile` (Fit, letterboxed) or covering it (Fill, cropped
    /// at the edges), centred, for a picture `aspect` wide. Frame guides are drawn on this rect,
    /// so a guide marks the same part of the picture in Fit and Fill.
    public static func picture(in tile: MonitorRect, fill: Bool, aspect: Double = 16.0 / 9)
        -> MonitorRect
    {
        guard tile.width > 0, tile.height > 0, aspect > 0 else { return MonitorRect() }
        // Fit meets the tile's narrower side, Fill its wider one.
        let matchesWidth = (tile.width / tile.height > aspect) == fill
        let width = matchesWidth ? tile.width : tile.height * aspect
        let height = matchesWidth ? tile.width / aspect : tile.height
        return MonitorRect(
            x: tile.x + (tile.width - width) / 2, y: tile.y + (tile.height - height) / 2,
            width: width, height: height)
    }

    /// `count` cells of a `columns` by `rows` grid filling `frame`, row by row. `widescreen`
    /// makes every cell 16:9 and centres the block in the frame.
    private static func tiled(
        _ cells: (columns: Int, rows: Int), count: Int, in frame: MonitorRect, gap: Double,
        widescreen: Bool
    ) -> [MonitorRect] {
        let columns = Double(cells.columns)
        let rows = Double(cells.rows)
        var width = max(1, (frame.width - (columns - 1) * gap) / columns)
        var height = max(1, (frame.height - (rows - 1) * gap) / rows)
        var left = frame.x
        var top = frame.y
        if widescreen {
            width = min(width, height * 16 / 9)
            height = width * 9 / 16
            left += (frame.width - (columns * width + (columns - 1) * gap)) / 2
            top += (frame.height - (rows * height + (rows - 1) * gap)) / 2
        }
        return (0..<count).map { position in
            .init(
                x: left + Double(position % cells.columns) * (width + gap),
                y: top + Double(position / cells.columns) * (height + gap),
                width: width, height: height)
        }
    }
}
