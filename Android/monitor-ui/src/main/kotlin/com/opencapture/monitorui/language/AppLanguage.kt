package com.opencapture.monitorui.language

/**
 * An interface language the apps can offer (S13-001), named in its own language so an operator
 * finds it whatever language the interface is in (Swift twin: `AppLanguage`).
 *
 * @property tag BCP 47 tag, as Android locale lists and Apple localizations name it ("pt-BR", "zh-Hans").
 * @property endonym The language's own name: the picker shows it in every interface language.
 * @property isRightToLeft Text runs right to left (Arabic, Urdu).
 */
public data class AppLanguage(val tag: String, val endonym: String, val isRightToLeft: Boolean = false)

/** The languages of the roadmap list (S13-001), in its order. An app offers the ones it ships. */
public object AppLanguageCatalog {
    public val all: List<AppLanguage> = listOf(
        AppLanguage("en", "English"),
        AppLanguage("ar", "العربية", isRightToLeft = true),
        AppLanguage("bn", "বাংলা"),
        AppLanguage("de", "Deutsch"),
        AppLanguage("fr", "Français"),
        AppLanguage("hi", "हिन्दी"),
        AppLanguage("id", "Bahasa Indonesia"),
        AppLanguage("it", "Italiano"),
        AppLanguage("ja", "日本語"),
        AppLanguage("ko", "한국어"),
        AppLanguage("pl", "Polski"),
        AppLanguage("pt-BR", "Português (Brasil)"),
        AppLanguage("ru", "Русский"),
        AppLanguage("es-419", "Español (Latinoamérica)"),
        AppLanguage("th", "ไทย"),
        AppLanguage("tr", "Türkçe"),
        AppLanguage("uk", "Українська"),
        AppLanguage("ur", "اردو", isRightToLeft = true),
        AppLanguage("vi", "Tiếng Việt"),
        AppLanguage("zh-Hans", "简体中文"),
        AppLanguage("zh-Hant", "繁體中文"),
    )

    /** The catalog language a platform tag names, whatever its case or separator ("zh_Hans"). */
    public fun language(tag: String): AppLanguage? {
        val key = normalized(tag)
        return all.firstOrNull { normalized(it.tag) == key }
    }

    /**
     * The catalog language a preferred tag asks for: the exact tag, else the longest shipped tag it
     * starts with at a subtag boundary ("ja-JP" asks for "ja", "zh-Hans-CN" for "zh-Hans").
     */
    internal fun match(tag: String, languages: List<AppLanguage>): AppLanguage? {
        val key = normalized(tag)
        return languages.firstOrNull { normalized(it.tag) == key }
            ?: languages.filter { key.startsWith(normalized(it.tag) + "-") }.maxByOrNull { it.tag.length }
    }

    internal fun normalized(tag: String): String = tag.replace('_', '-').lowercase()
}

/** The operator's interface language: the system's, or one the app ships. */
public sealed interface AppLanguageChoice {
    /** The language list to save: one tag, or `null` to clear the override and follow the system. */
    public val preferredTags: List<String>?

    public data object System : AppLanguageChoice {
        override val preferredTags: List<String>? get() = null
    }

    /** A catalog tag ([AppLanguage.tag]). */
    public data class Language(val tag: String) : AppLanguageChoice {
        override val preferredTags: List<String> get() = listOf(tag)
    }

    public companion object {
        /**
         * The choice a saved language list holds. No list, an empty one or a language the app no
         * longer ships follows the system.
         */
        public fun of(preferredTags: List<String>?, shipped: List<String>): AppLanguageChoice {
            val first = preferredTags?.firstOrNull() ?: return System
            val language = AppLanguageCatalog.match(first, AppLanguageOptions.shippedLanguages(shipped)) ?: return System
            return Language(language.tag)
        }
    }
}

/**
 * One row of the language picker.
 *
 * @property language The catalog language; `null` for System Default, which the view titles in the
 *   interface language.
 */
public data class AppLanguageOption(val choice: AppLanguageChoice, val language: AppLanguage?) {
    public val id: String get() = language?.tag ?: "system"
}

/** The language picker's rows (S13-001). */
public object AppLanguageOptions {
    /**
     * System Default first, then each language the app ships, in catalog order. [shipped] is the
     * app's localization list as the platform reports it; tags outside the catalog are left out.
     */
    public fun options(shipped: List<String>): List<AppLanguageOption> =
        listOf(AppLanguageOption(AppLanguageChoice.System, null)) +
            shippedLanguages(shipped).map { AppLanguageOption(AppLanguageChoice.Language(it.tag), it) }

    internal fun shippedLanguages(shipped: List<String>): List<AppLanguage> {
        val keys = shipped.map(AppLanguageCatalog::normalized).toSet()
        return AppLanguageCatalog.all.filter { AppLanguageCatalog.normalized(it.tag) in keys }
    }
}
