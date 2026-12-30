import Foundation
import MonitorPresentation
import Observation

/// One saved monitor setup: a name and the saved text of each part it holds (view assists, LUT,
/// guides, scopes and peaking, layouts, tool bar and panel places). It never holds a camera
/// value or the recording format, so applying one sends nothing to the camera.
///
/// Kotlin twin: `MonitorSetupPreset` in `:appkit`, same names.
public struct MonitorSetupPreset: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    /// Each part's saved text, by `MonitorSetupPart.key`. A part the app no longer composes is
    /// kept but not applied; a part the preset lacks leaves that piece of the monitor as it is.
    public var parts: [String: String]

    public init(id: String, name: String, parts: [String: String]) {
        self.id = id; self.name = name; self.parts = parts
    }
}

/// One piece of the monitor a preset saves and puts back. Shared owners supply their own parts
/// (`MonitorOperatorSessionModel.setupParts`); an app adds its own, such as its LUT selection.
/// `capture` returns nil when there is nothing to save.
@MainActor
public struct MonitorSetupPart {
    public let key: String
    public let capture: @MainActor () -> String?
    public let apply: @MainActor (String) -> Void
    /// Short labels for the preset's one-line summary, read from the saved text.
    public let summary: @MainActor (String) -> [String]

    public init(key: String, capture: @escaping @MainActor () -> String?,
        apply: @escaping @MainActor (String) -> Void,
        summary: @escaping @MainActor (String) -> [String] = { _ in [] }) {
        precondition(!key.isEmpty)
        self.key = key; self.capture = capture; self.apply = apply; self.summary = summary
    }

    /// A part over a `Codable` value, saved as JSON text.
    public static func codable<Value: Codable>(_ key: String, capture: @escaping @MainActor () -> Value?,
        apply: @escaping @MainActor (Value) -> Void,
        summary: @escaping @MainActor (Value) -> [String] = { _ in [] }) -> MonitorSetupPart {
        MonitorSetupPart(key: key, capture: {
            capture().flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
        }, apply: { text in
            if let value = try? JSONDecoder().decode(Value.self, from: Data(text.utf8)) { apply(value) }
        }, summary: { text in
            (try? JSONDecoder().decode(Value.self, from: Data(text.utf8))).map(summary) ?? []
        })
    }
}

/// Operator copy for monitor presets. Kotlin twin: `MonitorSetupPresetCopy`.
public enum MonitorSetupPresetCopy {
    public static let title = localized("Monitor Presets")
    public static let help =
        localized("Save this monitor's setup: view assists, LUT, guides, scopes and peaking, layouts, tool bar and panel places. Applying a preset never changes the camera or its recording format.")
    public static let saveNew = localized("Save New Preset")
    public static let saveOver = localized("Save to Preset")
    public static let rename = localized("Rename")
    public static let delete = localized("Delete")
    public static let apply = localized("Apply")
    public static let empty = localized("No monitor presets yet. Save one to switch the whole setup in one tap.")
    public static let rowHelp = localized("Tap to apply. Touch and hold to save over, rename or delete.")
    public static let nameLimit = 40

    public static func suggestedName(_ number: Int) -> String { localized("Preset \(number)") }
    public static func applied(_ name: String) -> String { localized("Applied \(name).") }
    public static func saved(_ name: String) -> String { localized("Saved \(name).") }
    public static func deleteMessage(_ name: String) -> String {
        localized("\(name) is removed from this device. The monitor and the camera are unchanged.")
    }

    /// One line naming what a preset holds, from its parts' labels: "LUT · PEAK · WAVE".
    public static func summary(_ labels: [String]) -> String {
        labels.isEmpty ? localized("No view assists on") : labels.joined(separator: " · ")
    }

    /// A trimmed, single-line name of at most `nameLimit` characters; nil when nothing is left.
    public static func normalizedName(_ raw: String) -> String? {
        let line = raw.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(nameLimit))
    }
}

/// The saved presets, as one JSON list under the app's `key` in its own `storage`. Reading absent
/// or malformed data gives an empty list and never rewrites the stored value.
/// Kotlin twin: `MonitorSetupPresetStore` over `SharedPreferences`.
public final class MonitorSetupPresetStore: @unchecked Sendable {
    private let storage: UserDefaults
    private let key: String

    public init(storage: UserDefaults, key: String) {
        precondition(!key.isEmpty)
        self.storage = storage; self.key = key
    }

    public func load() -> [MonitorSetupPreset] {
        guard let text = storage.string(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([MonitorSetupPreset].self, from: Data(text.utf8))) ?? []
    }

    public func save(_ presets: [MonitorSetupPreset]) {
        guard let data = try? JSONEncoder().encode(presets), let text = String(data: data, encoding: .utf8)
        else { return }
        storage.set(text, forKey: key)
    }
}

/// The Display tab's monitor presets: save the monitor's setup as a new preset or over one, apply
/// one in a tap, rename or delete it. It reads and writes only the parts it was given, none of
/// which reaches the camera. Kotlin twin: `MonitorSetupPresetsModel`.
@available(macOS 14, *)
@MainActor @Observable
public final class MonitorSetupPresetsModel {
    public private(set) var presets: [MonitorSetupPreset]
    /// The last save or apply, for the card's status line.
    public private(set) var message: String?
    /// Counts applied presets, so a view holding its own copy of a part (such as the tool bar's
    /// ranking) can read it again after an apply.
    public private(set) var appliedCount = 0
    @ObservationIgnored private let store: MonitorSetupPresetStore
    @ObservationIgnored private let parts: [MonitorSetupPart]
    @ObservationIgnored private let makeID: () -> String

    public init(store: MonitorSetupPresetStore, parts: [MonitorSetupPart],
        makeID: @escaping () -> String = { UUID().uuidString }) {
        precondition(Set(parts.map(\.key)).count == parts.count, "part keys must be unique")
        self.store = store; self.parts = parts; self.makeID = makeID
        presets = store.load()
    }

    /// The name a new preset takes when the operator gives none: the first free "Preset N".
    public var suggestedName: String {
        var number = presets.count + 1
        while taken(MonitorSetupPresetCopy.suggestedName(number), except: nil) { number += 1 }
        return MonitorSetupPresetCopy.suggestedName(number)
    }

    /// Saves the monitor as it is now under `name` (the suggested name when blank). A name another
    /// preset has gets a number, so every row reads differently.
    @discardableResult
    public func saveNew(name: String) -> MonitorSetupPreset {
        let preset = MonitorSetupPreset(id: makeID(), name: unique(name, except: nil), parts: captured())
        presets.append(preset)
        store.save(presets)
        message = MonitorSetupPresetCopy.saved(preset.name)
        return preset
    }

    /// Saves the monitor as it is now over `id`, keeping its name and place in the list.
    public func saveOver(_ id: String) {
        guard let index = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[index].parts = captured()
        store.save(presets)
        message = MonitorSetupPresetCopy.saved(presets[index].name)
    }

    /// Puts every saved part back on the monitor. Parts the preset lacks stay as they are.
    public func apply(_ id: String) {
        guard let preset = presets.first(where: { $0.id == id }) else { return }
        for part in parts {
            if let text = preset.parts[part.key] { part.apply(text) }
        }
        appliedCount += 1
        message = MonitorSetupPresetCopy.applied(preset.name)
    }

    /// A blank name keeps the old one.
    public func rename(_ id: String, to name: String) {
        guard let index = presets.firstIndex(where: { $0.id == id }),
            MonitorSetupPresetCopy.normalizedName(name) != nil else { return }
        presets[index].name = unique(name, except: id)
        store.save(presets)
    }

    public func delete(_ id: String) {
        guard presets.contains(where: { $0.id == id }) else { return }
        presets.removeAll { $0.id == id }
        store.save(presets)
        message = nil
    }

    /// The preset's one-line summary from the labels its parts read back.
    public func summary(_ preset: MonitorSetupPreset) -> String {
        MonitorSetupPresetCopy.summary(parts.flatMap { part in preset.parts[part.key].map(part.summary) ?? [] })
    }

    private func captured() -> [String: String] {
        var result: [String: String] = [:]
        for part in parts { if let text = part.capture() { result[part.key] = text } }
        return result
    }

    private func unique(_ raw: String, except id: String?) -> String {
        let base = MonitorSetupPresetCopy.normalizedName(raw) ?? suggestedName
        guard taken(base, except: id) else { return base }
        var number = 2
        while taken("\(base) \(number)", except: id) { number += 1 }
        return "\(base) \(number)"
    }

    private func taken(_ name: String, except id: String?) -> Bool {
        presets.contains { $0.id != id && $0.name.lowercased() == name.lowercased() }
    }
}
