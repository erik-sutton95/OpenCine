import Foundation
import MonitorPresentation
import OpenCineAppKit
import Testing

/// The language override lives where iOS Settings keeps a per-app language: `AppleLanguages` in the
/// app's own defaults (S13-001).
@Suite(.serialized) struct AppLanguageStoreTests {
    private let domain = "org.opencapture.tests.app-language.\(UUID().uuidString)"

    private func store() throws -> (AppLanguageStore, UserDefaults) {
        let defaults = try #require(UserDefaults(suiteName: domain))
        return (AppLanguageStore(defaults: defaults, domain: domain, shipped: ["en", "de", "ja"]), defaults)
    }

    @Test func freshAppFollowsTheSystemEvenThoughTheSystemListsLanguages() throws {
        let (store, defaults) = try store()
        defer { defaults.removePersistentDomain(forName: domain) }
        #expect(store.choice == .system)
        #expect(store.options.map(\.choice) == [.system, .language("en"), .language("de"), .language("ja")])
    }

    @Test func choosingALanguageSavesItAsTheAppsOwnLanguageList() throws {
        let (store, defaults) = try store()
        defer { defaults.removePersistentDomain(forName: domain) }
        store.select(.language("de"))
        #expect(store.choice == .language("de"))
        #expect(defaults.persistentDomain(forName: domain)?["AppleLanguages"] as? [String] == ["de"])
    }

    @Test func choosingSystemDefaultClearsTheOverride() throws {
        let (store, defaults) = try store()
        defer { defaults.removePersistentDomain(forName: domain) }
        store.select(.language("ja"))
        store.select(.system)
        #expect(store.choice == .system)
        #expect(defaults.persistentDomain(forName: domain)?["AppleLanguages"] == nil)
    }

    @Test func aLanguageSetInSettingsReadsBackAsTheLanguageItNames() throws {
        let (store, defaults) = try store()
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(["ja-JP"], forKey: "AppleLanguages")
        #expect(store.choice == .language("ja"))
    }
}
