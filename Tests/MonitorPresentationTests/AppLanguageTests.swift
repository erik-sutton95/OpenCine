import MonitorPresentation
import Testing

/// The language picker (S13-001): System Default first, then the languages the app ships, each in
/// its own name (Kotlin twin: AppLanguageTest).
struct AppLanguageTests {
    @Test func catalogListsTheTwentyOneLanguagesOnceInRoadmapOrder() {
        let tags = AppLanguageCatalog.all.map(\.tag)
        #expect(tags == [
            "en", "ar", "bn", "de", "fr", "hi", "id", "it", "ja", "ko", "pl", "pt-BR", "ru", "es-419",
            "th", "tr", "uk", "ur", "vi", "zh-Hans", "zh-Hant",
        ])
        #expect(Set(tags).count == tags.count)
    }

    @Test func onlyArabicAndUrduLayOutRightToLeft() {
        let rightToLeft = AppLanguageCatalog.all.filter(\.isRightToLeft).map(\.tag)
        #expect(rightToLeft == ["ar", "ur"])
    }

    @Test func eachLanguageIsNamedInItsOwnLanguage() {
        #expect(AppLanguageCatalog.language(tag: "de")?.endonym == "Deutsch")
        #expect(AppLanguageCatalog.language(tag: "ja")?.endonym == "日本語")
        #expect(AppLanguageCatalog.language(tag: "zh-Hans")?.endonym == "简体中文")
        #expect(AppLanguageCatalog.all.allSatisfy { !$0.endonym.isEmpty })
    }

    @Test func pickerOffersSystemDefaultFirstThenShippedLanguagesInCatalogOrder() {
        // Shipped as Apple lists bundle localizations: any order, Base and unknown tags included.
        let options = AppLanguageOptions.options(shipped: ["ja", "Base", "en", "de", "xx"])
        #expect(options.map(\.choice) == [.system, .language("en"), .language("de"), .language("ja")])
        #expect(options.first?.language == nil)
        #expect(options.dropFirst().map { $0.language?.endonym } == ["English", "Deutsch", "日本語"])
    }

    @Test func shippedTagsMatchWhateverCaseOrSeparatorThePlatformUses() {
        let options = AppLanguageOptions.options(shipped: ["EN", "zh_Hans", "pt-br", "es-419"])
        #expect(options.map(\.choice) == [
            .system, .language("en"), .language("pt-BR"), .language("es-419"), .language("zh-Hans"),
        ])
    }

    @Test func savedOverrideReadsBackAsTheLanguageItNames() {
        let shipped = ["en", "de", "ja"]
        #expect(AppLanguageChoice(preferredTags: nil, shipped: shipped) == .system)
        #expect(AppLanguageChoice(preferredTags: [], shipped: shipped) == .system)
        #expect(AppLanguageChoice(preferredTags: ["de"], shipped: shipped) == .language("de"))
        #expect(AppLanguageChoice(preferredTags: ["ja-JP"], shipped: shipped) == .language("ja"))
        // A language the app no longer ships falls back to the system choice.
        #expect(AppLanguageChoice(preferredTags: ["fr"], shipped: shipped) == .system)
    }

    @Test func aChoiceSavesAsOneTagOrClearsTheOverride() {
        #expect(AppLanguageChoice.system.preferredTags == nil)
        #expect(AppLanguageChoice.language("pt-BR").preferredTags == ["pt-BR"])
    }
}
