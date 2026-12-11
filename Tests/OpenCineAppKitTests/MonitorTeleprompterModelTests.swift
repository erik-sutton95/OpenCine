import Foundation
import MonitorPresentation
import Testing

@testable import OpenCineAppKit

@MainActor
struct MonitorTeleprompterModelTests {
    @Test func legacyTextAndPreferencesMigrateWithoutDecodingOrAutoplay() throws {
        guard #available(macOS 14, *) else { return }
        let key = "teleprompter-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer { try? FileManager.default.removeItem(at: file) }
        defer { defaults.removePersistentDomain(forName: key) }
        defaults.set(
            "Keep **these words** exactly.\n\nSecond paragraph.", forKey: "teleprompter.script")
        defaults.set(54.0, forKey: "teleprompter.fontSize")
        defaults.set(28.0, forKey: "teleprompter.speed")
        defaults.set(true, forKey: "teleprompter.mirrored")
        let model = modelForTest(defaults, file)
        #expect(model.script?.text == "Keep **these words** exactly.\n\nSecond paragraph.")
        #expect(model.script?.name == "Script" && model.script?.sourceURL == nil)
        #expect(model.fontSize == 54 && model.speed == 28 && model.mirrored)
        #expect(defaults.string(forKey: "teleprompter.script") == nil)
        #expect(modelForTest(defaults, file).script == model.script)
        #expect(model.showsPreview && model.backgroundOpacity == 0.4)
        #expect(!model.playing && model.position == 0)
    }

    @Test func previewCancelAndFailurePreserveTheAcceptedOfflineScript() async throws {
        guard #available(macOS 14, *) else { return }
        let key = "teleprompter-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer { try? FileManager.default.removeItem(at: file) }
        defer { defaults.removePersistentDomain(forName: key) }
        let model = modelForTest(defaults, file)
        model.previewPaste("Original script")
        model.useCandidate()
        model.previewPaste("Replacement script")
        #expect(model.script?.text == "Original script")
        model.cancelImport()
        #expect(!model.updateText("Invalid\u{0}script"))
        #expect(model.candidate == nil)
        #expect(model.script?.text == "Original script")
        await model.load { throw TestFailure.unavailable }.value
        #expect(model.error != nil)
        #expect(model.script?.text == "Original script")
        #expect(modelForTest(defaults, file).script?.text == "Original script")
    }

    @Test func failedFileReplacementKeepsTheOfflineCopyAndPreview() throws {
        guard #available(macOS 14, *) else { return }
        let key = "teleprompter-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        let file = directory.appendingPathComponent("script.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = modelForTest(defaults, file)
        model.previewPaste("Original script")
        #expect(model.useCandidate())
        // Put a directory at the script's file path to make the atomic write fail deterministically.
        let saved = directory.appendingPathComponent("previous.json")
        try FileManager.default.moveItem(at: file, to: saved)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        model.previewPaste("Replacement")
        #expect(!model.useCandidate())
        #expect(model.candidate?.text == "Replacement" && model.script?.text == "Original script")
        #expect(model.error == MonitorTeleprompterCopy.saveFailed)
        #expect(modelForTest(defaults, saved).script == model.script)
    }

    @Test func latestImportOwnsThePreviewEvenWhenCancelledWorkReturnsLate() async throws {
        guard #available(macOS 14, *) else { return }
        let key = "teleprompter-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer { try? FileManager.default.removeItem(at: file) }
        defer { defaults.removePersistentDomain(forName: key) }
        let model = modelForTest(defaults, file)
        let gate = ImportGate()
        let first = model.load {
            await gate.wait()
            return TeleprompterScript(text: "Old", name: "Old")
        }
        let second = model.load { TeleprompterScript(text: "Current", name: "Current") }
        await second.value
        await gate.release()
        await first.value
        #expect(model.candidate?.text == "Current")
        #expect(model.script == nil)
        #expect(!model.loading)
    }

    @Test func reopeningPreservesTextSourceAndSettingsButNeverRestartsPlayback() async throws {
        guard #available(macOS 14, *) else { return }
        let key = "teleprompter-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer { try? FileManager.default.removeItem(at: file) }
        defer { defaults.removePersistentDomain(forName: key) }
        let model = modelForTest(defaults, file)
        let url = try #require(URL(string: "https://example.com/script.md"))
        let script = TeleprompterScript(
            text: "First paragraph.\n\nSecond paragraph: café.", name: "script.md", sourceURL: url)
        await model.load { script }.value
        model.useCandidate()
        model.fontSize = 54
        model.speed = 28
        model.mirrored = true
        model.backgroundOpacity = 0.65
        model.showsPreview = false
        model.position = 120
        model.playing = true
        model.requestEditor()
        #expect(!model.playing)
        #expect(model.position == 120)
        #expect(model.updateText(script.text))
        #expect(model.position == 120 && !model.playing)
        let restored = modelForTest(defaults, file)
        #expect(restored.script == script)
        #expect(restored.fontSize == 54 && restored.speed == 28 && restored.mirrored)
        #expect(restored.backgroundOpacity == 0.65 && !restored.showsPreview)
        #expect(!restored.playing && restored.position == 0)
    }

    @Test(arguments: [10.0, 28.0, 100.0, 300.0])
    func savedSpeedRestoresAcrossTheFullSupportedRange(speed: Double) throws {
        guard #available(macOS 14, *) else { return }
        let key = "teleprompter-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer { try? FileManager.default.removeItem(at: file) }
        defer { defaults.removePersistentDomain(forName: key) }
        let model = modelForTest(defaults, file)
        model.speed = speed
        #expect(modelForTest(defaults, file).speed == speed)
    }

    @available(macOS 14, *)
    private func modelForTest(_ defaults: UserDefaults, _ file: URL) -> MonitorTeleprompterModel {
        MonitorTeleprompterModel(defaults: defaults, keyPrefix: "teleprompter.", scriptFile: file) { _ in
            throw TestFailure.unavailable
        }
    }

    private enum TestFailure: LocalizedError {
        case unavailable
        var errorDescription: String? { "Unavailable" }
    }
    private actor ImportGate {
        private var released = false
        private var waiter: CheckedContinuation<Void, Never>?
        func wait() async {
            if released { return }
            await withCheckedContinuation { waiter = $0 }
        }
        func release() {
            released = true
            waiter?.resume()
            waiter = nil
        }
    }
}
