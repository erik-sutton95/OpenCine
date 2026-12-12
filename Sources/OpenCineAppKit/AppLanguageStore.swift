import Foundation
import MonitorPresentation

/// The app's interface language override (S13-001). It is the `AppleLanguages` list in the app's
/// own defaults, the entry iOS Settings writes when the operator picks a language for the app, so
/// the in-app picker and Settings show the same choice. Without the entry the app follows the
/// system. The interface takes a new language the next time the app opens.
public struct AppLanguageStore {
    /// The defaults key Foundation reads the app's preferred languages from at launch.
    public static let preferredLanguagesKey = "AppleLanguages"

    private let defaults: UserDefaults
    private let domain: String?
    /// The localizations the app ships, as the platform lists them (Base is ignored).
    public let shipped: [String]

    /// `domain` names the defaults domain `defaults` writes: the bundle identifier for
    /// `.standard`, the suite name for a suite. Only that domain counts, never the system's list.
    public init(defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier,
        shipped: [String] = Bundle.main.localizations) {
        self.defaults = defaults; self.domain = domain; self.shipped = shipped
    }

    /// The saved choice; a language the app does not ship reads as the system choice.
    public var choice: AppLanguageChoice {
        let saved = domain.flatMap { defaults.persistentDomain(forName: $0)?[Self.preferredLanguagesKey] }
        return AppLanguageChoice(preferredTags: saved as? [String], shipped: shipped)
    }

    /// The picker rows: System Default, then the shipped languages.
    public var options: [AppLanguageOption] { AppLanguageOptions.options(shipped: shipped) }

    /// Saves `choice`: a language becomes the app's own list, System Default removes it.
    public func select(_ choice: AppLanguageChoice) {
        if let tags = choice.preferredTags {
            defaults.set(tags, forKey: Self.preferredLanguagesKey)
        } else {
            defaults.removeObject(forKey: Self.preferredLanguagesKey)
        }
    }
}
