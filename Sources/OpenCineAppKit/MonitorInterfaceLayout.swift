import Foundation
import Observation

/// A camera value tile in the capture strip that the operator can show or hide. A source offers
/// the tiles it reports. Kelvin and tint stay inside White Balance, and dual base inside ISO.
/// Kotlin twin: `MonitorReadoutTile`.
public enum MonitorReadoutTile: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case mode
    case aperture
    case shutter
    case iso
    case exposureCompensation
    case whiteBalance
    case focus
    case metering
    case stabilization
    case audio
    case photoTimer
    case releaseMode
    case photoQuality
    case imageArea
    case pictureControl

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mode: localized("Mode")
        case .aperture: localized("Aperture")
        case .shutter: localized("Shutter")
        case .iso: localized("ISO")
        case .exposureCompensation: localized("Exposure Compensation")
        case .whiteBalance: localized("White Balance")
        case .focus: localized("Focus")
        case .metering: localized("Metering")
        case .stabilization: localized("Stabilization")
        case .audio: localized("Audio")
        case .photoTimer: localized("Photo Timer")
        case .releaseMode: localized("Release Mode")
        case .photoQuality: localized("Photo Quality")
        case .imageArea: localized("Image Area")
        case .pictureControl: localized("Picture Control")
        }
    }

    /// What the tile carries besides its own value, where its title does not say.
    public var help: String? {
        switch self {
        case .whiteBalance: localized("Kelvin and tint show inside this tile.")
        case .iso: localized("Dual base ISO shows inside this tile.")
        default: nil
        }
    }
}

/// The operator's interface choices: the readout tiles hidden in video and in photo, and one
/// size for the camera values along the bottom. The record button keeps its
/// size. Kotlin twin: `MonitorInterfaceLayout`.
public struct MonitorInterfaceLayout: Codable, Equatable, Sendable {
    public static let sizeRange = 70...160
    public static let sizeStep = 5
    public static let defaultSize = 100

    public var hiddenVideo: Set<MonitorReadoutTile>
    public var hiddenPhoto: Set<MonitorReadoutTile>
    /// Always inside `sizeRange` and on a `sizeStep`.
    public private(set) var sizePercent: Int

    public init(hiddenVideo: Set<MonitorReadoutTile> = [], hiddenPhoto: Set<MonitorReadoutTile> = [],
        sizePercent: Int = defaultSize) {
        self.hiddenVideo = hiddenVideo; self.hiddenPhoto = hiddenPhoto
        self.sizePercent = Self.steppedSize(sizePercent)
    }

    /// `percent` clamped to `sizeRange` and rounded to the nearest `sizeStep`.
    public static func steppedSize(_ percent: Int) -> Int {
        let clamped = min(sizeRange.upperBound, max(sizeRange.lowerBound, percent))
        let steps = (Double(clamped - sizeRange.lowerBound) / Double(sizeStep)).rounded()
        return sizeRange.lowerBound + Int(steps) * sizeStep
    }

    /// The camera values size as a factor: 1 at 100%.
    public var scale: Double { Double(sizePercent) / 100 }

    public mutating func setSize(_ percent: Int) { sizePercent = Self.steppedSize(percent) }

    public func isShown(_ tile: MonitorReadoutTile, photo: Bool) -> Bool {
        !(photo ? hiddenPhoto : hiddenVideo).contains(tile)
    }

    public mutating func setShown(_ shown: Bool, _ tile: MonitorReadoutTile, photo: Bool) {
        if photo {
            if shown { hiddenPhoto.remove(tile) } else { hiddenPhoto.insert(tile) }
        } else if shown {
            hiddenVideo.remove(tile)
        } else {
            hiddenVideo.insert(tile)
        }
    }

    private enum CodingKeys: String, CodingKey { case hiddenVideo, hiddenPhoto, sizePercent }

    /// Missing keys take their defaults, and a tile this build does not know is dropped.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func tiles(_ key: CodingKeys) throws -> Set<MonitorReadoutTile> {
            Set((try c.decodeIfPresent([String].self, forKey: key) ?? []).compactMap(MonitorReadoutTile.init(rawValue:)))
        }
        self.init(hiddenVideo: try tiles(.hiddenVideo), hiddenPhoto: try tiles(.hiddenPhoto),
            sizePercent: try c.decodeIfPresent(Int.self, forKey: .sizePercent) ?? Self.defaultSize)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hiddenVideo.map(\.rawValue).sorted(), forKey: .hiddenVideo)
        try c.encode(hiddenPhoto.map(\.rawValue).sorted(), forKey: .hiddenPhoto)
        try c.encode(sizePercent, forKey: .sizePercent)
    }
}

/// The interface layout under an app key, as JSON. Unreadable storage reads as the default and
/// is only replaced by the next change.
public final class MonitorInterfaceLayoutStore: @unchecked Sendable {
    private let storage: UserDefaults
    private let key: String

    public init(storage: UserDefaults, key: String) {
        precondition(!key.isEmpty)
        self.storage = storage; self.key = key
    }

    public func load() -> MonitorInterfaceLayout {
        storage.data(forKey: key).flatMap { try? JSONDecoder().decode(MonitorInterfaceLayout.self, from: $0) }
            ?? MonitorInterfaceLayout()
    }

    public func save(_ layout: MonitorInterfaceLayout) {
        if let data = try? JSONEncoder().encode(layout) { storage.set(data, forKey: key) }
    }
}

/// Settings copy for the readouts and layout card. Kotlin twin: `MonitorInterfaceLayoutCopy`.
public enum MonitorInterfaceLayoutCopy {
    public static let title = localized("Readouts and Layout")
    public static let size = localized("Camera Values Size")
    public static let sizeHelp = localized("Scales the camera values along the bottom, 70 to 160%. The record button keeps its size.")
    public static let smaller = localized("Smaller")
    public static let larger = localized("Larger")
    public static let videoTiles = localized("Video readouts")
    public static let photoTiles = localized("Photo readouts")
    public static let tilesHelp = localized("Hidden readouts leave the capture strip; the camera keeps its settings.")
    public static let resetPositions = localized("Reset On-Screen Tool Positions")
    public static let resetPositionsHelp =
        localized("Puts the scopes, meters and false color key back where they start, in both orientations.")
    public static let positionsReset = localized("Tool positions reset.")
    public static func sizeLabel(_ percent: Int) -> String { "\(percent)%" }
}

/// The operator's readout tiles and camera values size over the store, for the tiles this app's
/// sources report in video and in photo. Kotlin twin: `MonitorInterfaceLayoutModel`.
@available(macOS 14, *)
@MainActor @Observable
public final class MonitorInterfaceLayoutModel {
    public let videoTiles: [MonitorReadoutTile]
    public let photoTiles: [MonitorReadoutTile]
    public private(set) var layout: MonitorInterfaceLayout
    @ObservationIgnored private let store: MonitorInterfaceLayoutStore

    public init(store: MonitorInterfaceLayoutStore, videoTiles: [MonitorReadoutTile],
        photoTiles: [MonitorReadoutTile]) {
        self.store = store; self.videoTiles = videoTiles; self.photoTiles = photoTiles
        layout = store.load()
    }

    public var sizePercent: Int { layout.sizePercent }
    public var scale: Double { layout.scale }
    public var canShrink: Bool { sizePercent > MonitorInterfaceLayout.sizeRange.lowerBound }
    public var canGrow: Bool { sizePercent < MonitorInterfaceLayout.sizeRange.upperBound }

    /// One `sizeStep` larger (positive `steps`) or smaller.
    public func stepSize(by steps: Int) {
        update { $0.setSize($0.sizePercent + steps * MonitorInterfaceLayout.sizeStep) }
    }

    public func isShown(_ tile: MonitorReadoutTile, photo: Bool) -> Bool { layout.isShown(tile, photo: photo) }

    public func toggle(_ tile: MonitorReadoutTile, photo: Bool) {
        update { $0.setShown(!$0.isShown(tile, photo: photo), tile, photo: photo) }
    }

    /// `items` without the hidden tiles. An item with no tile always shows.
    public func shown<Item>(_ items: [Item], photo: Bool, tile: (Item) -> MonitorReadoutTile?) -> [Item] {
        items.filter { item in tile(item).map { layout.isShown($0, photo: photo) } ?? true }
    }

    /// Puts a saved layout back (a monitor preset).
    public func restore(_ saved: MonitorInterfaceLayout) { update { $0 = saved } }

    /// The layout as a monitor preset part.
    public var setupPart: MonitorSetupPart {
        .codable(MonitorSetupPartKeys.interface, capture: { [weak self] in self?.layout },
            apply: { [weak self] (saved: MonitorInterfaceLayout) in self?.restore(saved) })
    }

    private func update(_ change: (inout MonitorInterfaceLayout) -> Void) {
        var next = layout
        change(&next)
        guard next != layout else { return }
        layout = next
        store.save(next)
    }
}
