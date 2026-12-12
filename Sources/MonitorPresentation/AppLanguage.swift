import Foundation

/// An interface language the apps can offer (S13-001), named in its own language so an operator
/// finds it whatever language the interface is in.
public struct AppLanguage: Hashable, Sendable {
    /// BCP 47 tag, as Apple localizations and Android locale lists name it ("pt-BR", "zh-Hans").
    public let tag: String
    /// The language's own name: the picker shows it in every interface language.
    public let endonym: String
    /// Text runs right to left (Arabic, Urdu).
    public let isRightToLeft: Bool

    public init(tag: String, endonym: String, isRightToLeft: Bool = false) {
        self.tag = tag; self.endonym = endonym; self.isRightToLeft = isRightToLeft
    }
}

/// The languages of the roadmap list (S13-001), in its order. An app offers the ones it ships.
public enum AppLanguageCatalog {
    public static let all: [AppLanguage] = [
        AppLanguage(tag: "en", endonym: "English"),
        AppLanguage(tag: "ar", endonym: "العربية", isRightToLeft: true),
        AppLanguage(tag: "bn", endonym: "বাংলা"),
        AppLanguage(tag: "de", endonym: "Deutsch"),
        AppLanguage(tag: "fr", endonym: "Français"),
        AppLanguage(tag: "hi", endonym: "हिन्दी"),
        AppLanguage(tag: "id", endonym: "Bahasa Indonesia"),
        AppLanguage(tag: "it", endonym: "Italiano"),
        AppLanguage(tag: "ja", endonym: "日本語"),
        AppLanguage(tag: "ko", endonym: "한국어"),
        AppLanguage(tag: "pl", endonym: "Polski"),
        AppLanguage(tag: "pt-BR", endonym: "Português (Brasil)"),
        AppLanguage(tag: "ru", endonym: "Русский"),
        AppLanguage(tag: "es-419", endonym: "Español (Latinoamérica)"),
        AppLanguage(tag: "th", endonym: "ไทย"),
        AppLanguage(tag: "tr", endonym: "Türkçe"),
        AppLanguage(tag: "uk", endonym: "Українська"),
        AppLanguage(tag: "ur", endonym: "اردو", isRightToLeft: true),
        AppLanguage(tag: "vi", endonym: "Tiếng Việt"),
        AppLanguage(tag: "zh-Hans", endonym: "简体中文"),
        AppLanguage(tag: "zh-Hant", endonym: "繁體中文"),
    ]

    /// The catalog language a platform tag names, whatever its case or separator ("zh_Hans").
    public static func language(tag: String) -> AppLanguage? {
        let key = normalized(tag)
        return all.first { normalized($0.tag) == key }
    }

    /// The catalog language a preferred tag asks for: the exact tag, else the longest shipped tag
    /// it starts with at a subtag boundary ("ja-JP" asks for "ja", "zh-Hans-CN" for "zh-Hans").
    static func match(_ tag: String, in languages: [AppLanguage]) -> AppLanguage? {
        let key = normalized(tag)
        if let exact = languages.first(where: { normalized($0.tag) == key }) { return exact }
        return languages.filter { key.hasPrefix(normalized($0.tag) + "-") }
            .max { $0.tag.count < $1.tag.count }
    }

    static func normalized(_ tag: String) -> String {
        tag.replacingOccurrences(of: "_", with: "-").lowercased()
    }
}

/// The operator's interface language: the system's, or one the app ships.
public enum AppLanguageChoice: Hashable, Sendable {
    case system
    /// A catalog tag (``AppLanguage/tag``).
    case language(String)

    /// The choice a saved language list holds. No list, an empty one or a language the app no
    /// longer ships follows the system.
    public init(preferredTags: [String]?, shipped: [String]) {
        let languages = AppLanguageOptions.shippedLanguages(shipped)
        guard let first = preferredTags?.first, let language = AppLanguageCatalog.match(first, in: languages)
        else { self = .system; return }
        self = .language(language.tag)
    }

    /// The language list to save: one tag, or `nil` to clear the override and follow the system.
    public var preferredTags: [String]? {
        switch self {
        case .system: nil
        case .language(let tag): [tag]
        }
    }
}

/// One row of the language picker.
public struct AppLanguageOption: Hashable, Sendable, Identifiable {
    public let choice: AppLanguageChoice
    /// The catalog language; `nil` for System Default, which the view titles in the interface language.
    public let language: AppLanguage?

    public var id: String { language?.tag ?? "system" }
}

/// The language picker's rows (S13-001).
public enum AppLanguageOptions {
    /// System Default first, then each language the app ships, in catalog order. `shipped` is the
    /// app's localization list as the platform reports it; Base and tags outside the catalog are
    /// left out.
    public static func options(shipped: [String]) -> [AppLanguageOption] {
        [AppLanguageOption(choice: .system, language: nil)]
            + shippedLanguages(shipped).map { AppLanguageOption(choice: .language($0.tag), language: $0) }
    }

    static func shippedLanguages(_ shipped: [String]) -> [AppLanguage] {
        let keys = Set(shipped.map(AppLanguageCatalog.normalized))
        return AppLanguageCatalog.all.filter { keys.contains(AppLanguageCatalog.normalized($0.tag)) }
    }
}
