import Foundation
import MonitorPresentation
import Observation

/// Stable presentation values, independent of camera membership and network cleanup.
public enum MultiviewStageLayout: String, Codable, CaseIterable, Sendable {
    case grid = "2 × 2 grid"
    case centerStage = "Center stage"
    case sideBySide = "Side by side"
    case grid3x2 = "3 × 2 grid"
    case grid4x2 = "4 × 2 grid"

    public init(arrangement: MultiviewPresentationLayout.Arrangement) {
        self =
            switch arrangement {
            case .grid: .grid
            case .centerStage: .centerStage
            case .sideBySide: .sideBySide
            case .grid3x2: .grid3x2
            case .grid4x2: .grid4x2
            }
    }

    public var arrangement: MultiviewPresentationLayout.Arrangement {
        switch self {
        case .grid: .grid
        case .centerStage: .centerStage
        case .sideBySide: .sideBySide
        case .grid3x2: .grid3x2
        case .grid4x2: .grid4x2
        }
    }

    /// A stable name for accessibility identifiers (`multiview.layout.<key>`).
    public var key: String {
        switch self {
        case .grid: "grid"
        case .centerStage: "centerStage"
        case .sideBySide: "sideBySide"
        case .grid3x2: "grid3x2"
        case .grid4x2: "grid4x2"
        }
    }

    /// The layout picker's name.
    public var title: String {
        switch self {
        case .grid: "2 × 2"
        case .centerStage: localized("Center stage")
        case .sideBySide: localized("Side by side")
        case .grid3x2: "3 × 2"
        case .grid4x2: "4 × 2"
        }
    }

    /// The layouts a stage of `slots` offers, in picker order. A grid larger than the stage is
    /// not offered: 3 × 2 needs more than four slots and 4 × 2 more than six.
    public static func offered(slots: Int) -> [Self] {
        [.centerStage, .sideBySide, .grid, .grid3x2, .grid4x2].filter {
            switch $0 {
            case .grid3x2: slots > 4
            case .grid4x2: slots > 6
            default: true
            }
        }
    }
}

public struct MultiviewStagePreferences: Codable, Equatable, Sendable {
    public var layout: MultiviewStageLayout
    public var selected: Int
    public var fill: Bool
    public var clean: Bool
    public var toolsExpanded: Bool
    public var toolUsage: MonitorToolUsage
    /// The slot at each position, from the operator's drags; empty is slot order.
    public var order: [Int]
    /// GUIDES: frame lines on every tile, for `guideRatios`, masked outside when `guideMask`.
    public var guides: Bool
    public var guideRatios: Set<MonitorGuideAspect>
    /// The guides menu's ratio family.
    public var guideFamily: MonitorGuideFamily
    public var guideMask: Bool
    /// FALSE: false color on every tile the app paints.
    public var falseColor: Bool
    /// AUDIO: a meter on every tile with levels. On by default: a dead B-cam mic shows at once.
    public var audioMeters: Bool

    public init(
        layout: MultiviewStageLayout = .centerStage, selected: Int = 0, fill: Bool = false,
        clean: Bool = false, toolsExpanded: Bool = false, toolUsage: MonitorToolUsage = .init(),
        order: [Int] = [], guides: Bool = false, guideRatios: Set<MonitorGuideAspect> = [.cinema],
        guideFamily: MonitorGuideFamily = .film, guideMask: Bool = false, falseColor: Bool = false,
        audioMeters: Bool = true
    ) {
        self.layout = layout
        self.selected = selected
        self.fill = fill
        self.clean = clean
        self.toolsExpanded = toolsExpanded
        self.toolUsage = toolUsage
        self.order = order
        self.guides = guides
        self.guideRatios = guideRatios
        self.guideFamily = guideFamily
        self.guideMask = guideMask
        self.falseColor = falseColor
        self.audioMeters = audioMeters
    }

    private enum CodingKeys: String, CodingKey {
        case layout, selected, fill, clean, toolsExpanded, toolUsage, order
        case guides, guideRatios, guideFamily, guideMask, falseColor, audioMeters
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        layout =
            try values.decodeIfPresent(MultiviewStageLayout.self, forKey: .layout) ?? .centerStage
        selected = try values.decodeIfPresent(Int.self, forKey: .selected) ?? 0
        fill = try values.decodeIfPresent(Bool.self, forKey: .fill) ?? false
        clean = try values.decodeIfPresent(Bool.self, forKey: .clean) ?? false
        toolsExpanded = try values.decodeIfPresent(Bool.self, forKey: .toolsExpanded) ?? false
        toolUsage = try values.decodeIfPresent(MonitorToolUsage.self, forKey: .toolUsage) ?? .init()
        order = try values.decodeIfPresent([Int].self, forKey: .order) ?? []
        guides = try values.decodeIfPresent(Bool.self, forKey: .guides) ?? false
        // A ratio this build does not know is dropped, never the whole store.
        guideRatios = Set(
            (try values.decodeIfPresent([String].self, forKey: .guideRatios) ?? ["2.39:1"])
                .compactMap(MonitorGuideAspect.init(rawValue:)))
        guideFamily =
            (try values.decodeIfPresent(String.self, forKey: .guideFamily))
            .flatMap(MonitorGuideFamily.init(rawValue:)) ?? .film
        guideMask = try values.decodeIfPresent(Bool.self, forKey: .guideMask) ?? false
        falseColor = try values.decodeIfPresent(Bool.self, forKey: .falseColor) ?? false
        audioMeters = try values.decodeIfPresent(Bool.self, forKey: .audioMeters) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(layout, forKey: .layout)
        try values.encode(selected, forKey: .selected)
        try values.encode(fill, forKey: .fill)
        try values.encode(clean, forKey: .clean)
        try values.encode(toolsExpanded, forKey: .toolsExpanded)
        try values.encode(toolUsage, forKey: .toolUsage)
        try values.encode(order, forKey: .order)
        try values.encode(guides, forKey: .guides)
        try values.encode(guideRatios.map(\.rawValue).sorted(), forKey: .guideRatios)
        try values.encode(guideFamily.rawValue, forKey: .guideFamily)
        try values.encode(guideMask, forKey: .guideMask)
        try values.encode(falseColor, forKey: .falseColor)
        try values.encode(audioMeters, forKey: .audioMeters)
    }
}

/// The coordinator owns this state; transient editors, popups and sessions never enter it.
@available(macOS 14, *)
@MainActor @Observable
public final class MultiviewStageState {
    public private(set) var preferences = MultiviewStagePreferences()
    @ObservationIgnored private let slotCount: Int
    @ObservationIgnored private var save: ((MultiviewStagePreferences) -> Bool)?
    @ObservationIgnored private var hasStoredPreferences = false

    public init(slotCount: Int) {
        precondition(slotCount > 0)
        self.slotCount = slotCount
    }

    public var layout: MultiviewStageLayout {
        get { preferences.layout }
        set {
            var next = preferences
            next.layout = newValue
            update(next)
        }
    }
    public var selected: Int {
        get { preferences.selected }
        set {
            var next = preferences
            next.selected = newValue
            update(next)
        }
    }
    public var fill: Bool {
        get { preferences.fill }
        set {
            var next = preferences
            next.fill = newValue
            update(next)
        }
    }
    public var clean: Bool {
        get { preferences.clean }
        set {
            var next = preferences
            next.clean = newValue
            update(next)
        }
    }
    public var toolsExpanded: Bool {
        get { preferences.toolsExpanded }
        set {
            var next = preferences
            next.toolsExpanded = newValue
            update(next)
        }
    }
    public var toolUsage: MonitorToolUsage {
        get { preferences.toolUsage }
        set {
            var next = preferences
            next.toolUsage = newValue
            update(next)
        }
    }

    public var guides: Bool {
        get { preferences.guides }
        set {
            var next = preferences
            next.guides = newValue
            update(next)
        }
    }
    public var guideRatios: Set<MonitorGuideAspect> { preferences.guideRatios }
    public var guideFamily: MonitorGuideFamily {
        get { preferences.guideFamily }
        set {
            var next = preferences
            next.guideFamily = newValue
            update(next)
        }
    }
    public var guideMask: Bool {
        get { preferences.guideMask }
        set {
            var next = preferences
            next.guideMask = newValue
            update(next)
        }
    }
    public var falseColor: Bool {
        get { preferences.falseColor }
        set {
            var next = preferences
            next.falseColor = newValue
            update(next)
        }
    }
    public var audioMeters: Bool {
        get { preferences.audioMeters }
        set {
            var next = preferences
            next.audioMeters = newValue
            update(next)
        }
    }

    /// The GUIDES tool: off, or on with the chosen ratios (2.39:1 when none is left).
    public func toggleGuides() {
        var next = preferences
        next.guides.toggle()
        if next.guides && next.guideRatios.isEmpty { next.guideRatios = [.cinema] }
        update(next)
    }

    /// A ratio in the guides menu, as Live View's: several may show at once, and the last one off
    /// turns guides off.
    public func toggleGuide(_ ratio: MonitorGuideAspect) {
        var next = preferences
        if next.guideRatios.remove(ratio) == nil { next.guideRatios.insert(ratio) }
        next.guides = !next.guideRatios.isEmpty
        update(next)
    }

    /// The slot at each position: the operator's drag order, slot order until the first drag.
    public var order: [Int] {
        MultiviewPresentationLayout.positions(preferences.order, slots: slotCount)
    }

    /// Where `slot` is shown, counted from the first tile.
    public func position(of slot: Int) -> Int { order.firstIndex(of: slot) ?? slot }

    /// The letter on a slot's tile. It follows the position, so dragging the B camera into the
    /// second tile makes it B.
    public func letter(_ slot: Int) -> String { MultiviewTile.letter(position(of: slot)) }

    /// The layouts this stage offers, in picker order.
    public var layouts: [MultiviewStageLayout] { MultiviewStageLayout.offered(slots: slotCount) }

    /// Whether `layout` has a tile for each of `cameras` cameras.
    public func fits(_ layout: MultiviewStageLayout, cameras: Int) -> Bool {
        layout.arrangement.capacity(slots: slotCount) >= cameras
    }

    /// The slots the layout shows, in position order.
    public var shownSlots: [Int] {
        Array(order.prefix(layout.arrangement.capacity(slots: slotCount)))
    }

    /// A drag: `slot` trades places with the slot at `position` (a camera or an empty tile).
    public func move(_ slot: Int, to position: Int) {
        var order = order
        guard let from = order.firstIndex(of: slot), order.indices.contains(position),
            from != position
        else { return }
        order.swapAt(from, position)
        var next = preferences
        next.order = order
        update(next)
    }

    /// The layout picker: `layout`, with every camera in `occupied` kept on a tile.
    public func choose(_ layout: MultiviewStageLayout, occupied: Set<Int>) {
        var next = preferences
        next.layout = layout
        update(revealing(occupied, in: next))
    }

    /// Keeps every camera in `occupied` on screen: a layout too small for them gives way to the
    /// smallest grid that fits (Center stage past that), and a camera at a hidden position trades
    /// places with the first empty tile shown. The selection stays on a shown tile.
    public func reveal(occupied: Set<Int>) { update(revealing(occupied, in: preferences)) }

    private func revealing(_ occupied: Set<Int>, in value: MultiviewStagePreferences)
        -> MultiviewStagePreferences
    {
        var next = value
        let occupied = occupied.filter { (0..<slotCount).contains($0) }
        if !fits(next.layout, cameras: occupied.count) {
            next.layout =
                [MultiviewStageLayout.grid, .grid3x2, .grid4x2].first {
                    layouts.contains($0) && fits($0, cameras: occupied.count)
                } ?? .centerStage
        }
        var order = MultiviewPresentationLayout.positions(next.order, slots: slotCount)
        let capacity = next.layout.arrangement.capacity(slots: slotCount)
        for position in capacity..<slotCount where occupied.contains(order[position]) {
            guard let free = (0..<capacity).first(where: { !occupied.contains(order[$0]) })
            else { break }
            order.swapAt(free, position)
        }
        next.order = order
        let shown = order.prefix(capacity)
        if !shown.contains(next.selected) {
            next.selected = shown.first(where: occupied.contains) ?? order[0]
        }
        return next
    }

    public func attachPersistence(
        load: () -> MultiviewStagePreferences?, save: @escaping (MultiviewStagePreferences) -> Bool
    ) {
        self.save = save
        if let stored = load() {
            preferences = normalized(stored)
            hasStoredPreferences = true
        }
    }

    /// A deployed app's old journal may seed presentation once, never overwrite a newer store.
    public func importLegacy(_ value: MultiviewStagePreferences) {
        if !hasStoredPreferences { update(value) }
    }

    private func normalized(_ value: MultiviewStagePreferences) -> MultiviewStagePreferences {
        var next = value
        next.selected = min(slotCount - 1, max(0, next.selected))
        // Slot order is stored as no order, so a stage nobody rearranged keeps saving the same.
        let order = MultiviewPresentationLayout.positions(next.order, slots: slotCount)
        next.order = order == Array(0..<slotCount) ? [] : order
        return next
    }

    private func update(_ value: MultiviewStagePreferences) {
        let next = normalized(value)
        guard next != preferences else { return }
        preferences = next
        if save?(next) == true { hasStoredPreferences = true }
    }
}

/// The app supplies its existing preference domain and a presentation-only key.
public final class MultiviewStagePreferencesStore {
    private let storage: UserDefaults
    private let key: String

    public init(storage: UserDefaults, key: String) {
        precondition(!key.isEmpty)
        self.storage = storage
        self.key = key
    }

    public func load() -> MultiviewStagePreferences? {
        guard let data = storage.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(MultiviewStagePreferences.self, from: data)
    }

    @discardableResult public func save(_ value: MultiviewStagePreferences) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        storage.set(data, forKey: key)
        return true
    }
}

public enum MultiviewNetworkRestore: Sendable {
    case none
    case cameraNetworks

    public var closeQuestion: String {
        switch self {
        case .none: localized("Close Multiview? Recording continues.")
        case .cameraNetworks:
            "Close Multiview and return cameras to their own Wi-Fi? Recording continues."
        }
    }
    public static let closeAction = localized("Close monitoring")
}
