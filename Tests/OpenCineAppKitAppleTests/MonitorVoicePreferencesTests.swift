#if os(iOS)
import Foundation
import OpenCineAppKit
import OpenCineAppKitApple
import Testing

@Suite @MainActor struct MonitorVoicePreferencesTests {
    @Test func togglesPersistIndependently() throws {
        let suite = "voice.preferences.\(UUID().uuidString)"
        let storage = try #require(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        let preferences = MonitorVoicePreferences(storage: storage)
        #expect(preferences.allows(.start))
        #expect(preferences.allows(.stop))
        #expect(preferences.allows(.preset(1)))
        preferences.setEnabled(false, for: .stop)
        preferences.setEnabled(false, for: .preset)

        let restored = MonitorVoicePreferences(storage: storage)
        #expect(restored.allows(.start))
        #expect(!restored.allows(.stop))
        #expect(!restored.allows(.preset(1)))
        let isolated = MonitorVoicePreferences(storage: storage, key: "review.voice")
        #expect(isolated.allows(.stop))
        isolated.setEnabled(false, for: .start)
        #expect(MonitorVoicePreferences(storage: storage).allows(.start))
    }

    @Test func ignoresRemovedActionsWhileKeepingExistingChoices() throws {
        let suite = "voice.legacy-options.\(UUID().uuidString)"
        let storage = try #require(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        storage.set(["stop": false, "lens": true, "frameRate": true, "iso": true], forKey: "monitor.voice.actions")
        let preferences = MonitorVoicePreferences(storage: storage)
        let control = MonitorVoiceControl(preferences: preferences)
        #expect(!control.preferences.allows(.stop))
        control.preferences.setEnabled(false, for: .start)
        #expect(!preferences.allows(.start))
        #expect(storage.dictionary(forKey: "monitor.voice.actions") as? [String: Bool] ==
            ["start": false, "stop": false])
    }
}
#endif
