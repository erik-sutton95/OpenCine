package com.opencapture.monitorui.language

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The language picker (S13-001): System Default first, then the languages the app ships, each in its own name (Swift twin: AppLanguageTests). */
class AppLanguageTest {
    @Test
    fun `catalog lists the twenty-one languages once in roadmap order`() {
        val tags = AppLanguageCatalog.all.map { it.tag }
        assertEquals(listOf("en", "ar", "bn", "de", "fr", "hi", "id", "it", "ja", "ko", "pl", "pt-BR", "ru", "es-419",
            "th", "tr", "uk", "ur", "vi", "zh-Hans", "zh-Hant"), tags)
        assertEquals(tags.size, tags.toSet().size)
    }

    @Test
    fun `only Arabic and Urdu lay out right to left`() {
        assertEquals(listOf("ar", "ur"), AppLanguageCatalog.all.filter { it.isRightToLeft }.map { it.tag })
    }

    @Test
    fun `each language is named in its own language`() {
        assertEquals("Deutsch", AppLanguageCatalog.language("de")?.endonym)
        assertEquals("日本語", AppLanguageCatalog.language("ja")?.endonym)
        assertEquals("简体中文", AppLanguageCatalog.language("zh-Hans")?.endonym)
        assertTrue(AppLanguageCatalog.all.all { it.endonym.isNotEmpty() })
    }

    @Test
    fun `picker offers System Default first then shipped languages in catalog order`() {
        val options = AppLanguageOptions.options(listOf("ja", "Base", "en", "de", "xx"))
        assertEquals(listOf(AppLanguageChoice.System, AppLanguageChoice.Language("en"), AppLanguageChoice.Language("de"),
            AppLanguageChoice.Language("ja")), options.map { it.choice })
        assertNull(options.first().language)
        assertEquals(listOf("English", "Deutsch", "日本語"), options.drop(1).map { it.language?.endonym })
    }

    @Test
    fun `shipped tags match whatever case or separator the platform uses`() {
        val options = AppLanguageOptions.options(listOf("EN", "zh_Hans", "pt-br", "es-419"))
        assertEquals(listOf(AppLanguageChoice.System, AppLanguageChoice.Language("en"), AppLanguageChoice.Language("pt-BR"),
            AppLanguageChoice.Language("es-419"), AppLanguageChoice.Language("zh-Hans")), options.map { it.choice })
    }

    @Test
    fun `saved override reads back as the language it names`() {
        val shipped = listOf("en", "de", "ja")
        assertEquals(AppLanguageChoice.System, AppLanguageChoice.of(null, shipped))
        assertEquals(AppLanguageChoice.System, AppLanguageChoice.of(emptyList(), shipped))
        assertEquals(AppLanguageChoice.Language("de"), AppLanguageChoice.of(listOf("de"), shipped))
        assertEquals(AppLanguageChoice.Language("ja"), AppLanguageChoice.of(listOf("ja-JP"), shipped))
        // A language the app no longer ships falls back to the system choice.
        assertEquals(AppLanguageChoice.System, AppLanguageChoice.of(listOf("fr"), shipped))
    }

    @Test
    fun `a choice saves as one tag or clears the override`() {
        assertNull(AppLanguageChoice.System.preferredTags)
        assertEquals(listOf("pt-BR"), AppLanguageChoice.Language("pt-BR").preferredTags)
    }
}
