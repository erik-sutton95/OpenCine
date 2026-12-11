import Foundation

/// A user-facing string from this module's String Catalog, `Resources/Localizable.xcstrings`
/// (S13-001; docs/ui/localisation.md). `@usableFromInline` so a public default argument can name
/// it; it still reads this module's bundle, never the app's.
@usableFromInline func localized(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .module)
}
