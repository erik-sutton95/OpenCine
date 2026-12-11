import Foundation
import MonitorPresentation
import Observation

/// One saved script and its transient reader/import state, retained independently of a camera.
@available(macOS 14, *)
@MainActor @Observable
public final class MonitorTeleprompterModel {
    /// The script accepted by the operator, available offline.
    public private(set) var script: TeleprompterScript?
    /// The candidate remains separate until the operator chooses Use script.
    public private(set) var candidate: TeleprompterScript?
    /// Whether a cancellable import is running.
    public private(set) var loading = false
    /// The last import failure, without replacing the saved script.
    public private(set) var error: String?
    /// Requests the shared editor from an empty palette tile or its inspector.
    public var editorRequested = false
    /// Font size in logical display points.
    public var fontSize: Double {
        didSet { defaults.set(fontSize, forKey: keyPrefix + "fontSize") }
    }
    /// Scroll speed in logical display points per second.
    public var speed: Double { didSet { defaults.set(speed, forKey: keyPrefix + "speed") } }
    /// Mirrors text for a reflecting prompter; controls remain readable.
    public var mirrored: Bool { didSet { defaults.set(mirrored, forKey: keyPrefix + "mirrored") } }
    /// The black reading plate's opacity; text stays opaque.
    public var backgroundOpacity: Double {
        didSet { defaults.set(backgroundOpacity, forKey: keyPrefix + "backgroundOpacity") }
    }
    /// Whether the existing live picture stays visible behind the reader.
    public var showsPreview: Bool {
        didSet { defaults.set(showsPreview, forKey: keyPrefix + "showsPreview") }
    }
    /// Playback is transient and never starts when a reader becomes visible.
    public var playing = false
    /// The explicit reset revision, separate from per-frame scrolling.
    public private(set) var resetID = 0
    /// Native readers update this without invalidating the whole monitor every frame.
    @ObservationIgnored public var position: Double = 0
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keyPrefix: String
    @ObservationIgnored private let scriptFile: URL
    @ObservationIgnored private let loadLink: @MainActor (URL) async throws -> TeleprompterScript
    @ObservationIgnored public let requiresInternetConsent: @MainActor () -> Bool
    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private var importRevision = 0

    /// The host owns the preference namespace, private document location and camera-network handoff.
    public init(
        defaults: UserDefaults, keyPrefix: String, scriptFile: URL,
        requiresInternetConsent: @escaping @MainActor () -> Bool = { false },
        loadLink: @escaping @MainActor (URL) async throws -> TeleprompterScript
    ) {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
        self.scriptFile = scriptFile
        self.requiresInternetConsent = requiresInternetConsent
        self.loadLink = loadLink
        if let data = try? Data(contentsOf: scriptFile) {
            script = try? JSONDecoder().decode(TeleprompterScript.self, from: data)
        } else if let text = defaults.string(forKey: keyPrefix + "script"), !text.isEmpty {
            let previous = TeleprompterScript(text: text, name: defaults.string(forKey: keyPrefix + "name")
                ?? MonitorTeleprompterCopy.script,
                sourceURL: defaults.string(forKey: keyPrefix + "sourceURL").flatMap(URL.init(string:)))
            script = previous
            if (try? Self.write(previous, to: scriptFile)) != nil {
                for suffix in ["script", "name", "sourceURL"] { defaults.removeObject(forKey: keyPrefix + suffix) }
            }
        }
        fontSize = min(
            72, max(24, defaults.object(forKey: keyPrefix + "fontSize") as? Double ?? 40))
        speed = min(300, max(10, defaults.object(forKey: keyPrefix + "speed") as? Double ?? 36))
        mirrored = defaults.bool(forKey: keyPrefix + "mirrored")
        backgroundOpacity = min(
            1, max(0, defaults.object(forKey: keyPrefix + "backgroundOpacity") as? Double ?? 0.4))
        showsPreview = defaults.object(forKey: keyPrefix + "showsPreview") as? Bool ?? true
    }

    /// Opens the editor without changing camera or assist state.
    public func requestEditor() {
        pause()
        editorRequested = true
    }
    /// Pauses and retains the current reading position.
    public func pause() { playing = false }
    /// Pauses and returns to the beginning.
    public func reset() {
        pause()
        position = 0
        resetID += 1
    }

    /// Validates an explicit paste and presents it for review.
    public func previewPaste(_ text: String) {
        cancelImport()
        pause()
        do { candidate = try TeleprompterScriptImport.paste(text) } catch {
            self.error = (error as? TeleprompterScriptImportError)?.errorDescription ?? MonitorTeleprompterCopy.loadFailed
        }
    }

    /// Loads a candidate with cancellation and latest-request ownership.
    @discardableResult
    public func load(using operation: @escaping @Sendable () async throws -> TeleprompterScript)
        -> Task<Void, Never>
    {
        cancelImport()
        pause()
        loading = true
        let revision = importRevision
        let task = Task { [weak self] in
            do {
                let value = try await operation()
                try Task.checkCancellation()
                guard let self, self.importRevision == revision else { return }
                self.candidate = value
                self.loading = false
                self.importTask = nil
            } catch {
                guard let self, self.importRevision == revision else { return }
                self.loading = false
                self.importTask = nil
                if !(error is CancellationError) { self.error = (error as? TeleprompterScriptImportError)?.errorDescription ?? MonitorTeleprompterCopy.loadFailed }
            }
        }
        importTask = task
        return task
    }

    /// Loads a validated address through the host's network action.
    @discardableResult public func loadRemote(_ url: URL) -> Task<Void, Never> {
        load { [loadLink] in try await loadLink(url) }
    }

    /// Cancels pending work and discards its preview while preserving the accepted script.
    public func cancelImport() {
        importRevision += 1
        importTask?.cancel()
        importTask = nil
        loading = false
        candidate = nil
        error = nil
    }

    /// Explicitly accepts the preview, saves it offline and resets only the reader.
    @discardableResult public func useCandidate() -> Bool {
        guard let candidate, save(candidate) else { return false }
        self.candidate = nil
        reset()
        return true
    }

    /// Validates a correction before saving; a rejected draft leaves the accepted script intact.
    @discardableResult
    public func updateText(_ text: String) -> Bool {
        pause()
        do {
            let validated = try TeleprompterScriptImport.paste(text)
            return save(TeleprompterScript(
                text: validated.text, name: script?.name ?? MonitorTeleprompterCopy.script, sourceURL: script?.sourceURL))
        } catch {
            self.error = (error as? TeleprompterScriptImportError)?.errorDescription ?? MonitorTeleprompterCopy.loadFailed
            return false
        }
    }

    private func save(_ value: TeleprompterScript) -> Bool {
        do {
            try Self.write(value, to: scriptFile)
            script = value
            error = nil
            return true
        } catch {
            self.error = MonitorTeleprompterCopy.saveFailed
            return false
        }
    }

    private static func write(_ value: TeleprompterScript, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
