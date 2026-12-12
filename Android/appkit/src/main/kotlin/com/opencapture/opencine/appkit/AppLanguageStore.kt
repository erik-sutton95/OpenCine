package com.opencapture.opencine.appkit

import android.app.Activity
import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.os.LocaleList
import androidx.annotation.XmlRes
import org.xmlpull.v1.XmlPullParser
import com.opencapture.monitorui.language.AppLanguageChoice
import com.opencapture.monitorui.language.AppLanguageOption
import com.opencapture.monitorui.language.AppLanguageOptions

/**
 * The app's interface language override (S13-001; Swift twin: `AppLanguageStore`).
 *
 * From Android 13 it is the system's per-app language ([LocaleManager]), the one Android Settings
 * shows for the app; the system recreates the activities when it changes. Before 13 the app's own
 * preferences keep it: each activity applies it with [wrap] in `attachBaseContext`, and [select]
 * recreates the activity it is given. Without an override the app follows the system.
 *
 * @property shipped The languages the app ships, as BCP 47 tags ("en", "de", "zh-Hans").
 */
public class AppLanguageStore(context: Context, public val shipped: List<String>) {
    private val context = context.applicationContext

    /** The saved choice; a language the app does not ship reads as the system choice. */
    public val choice: AppLanguageChoice get() = AppLanguageChoice.of(savedTags(context), shipped)

    /** The picker rows: System Default, then the shipped languages. */
    public val options: List<AppLanguageOption> get() = AppLanguageOptions.options(shipped)

    /**
     * Saves [choice]. Android 13 and later apply it at once; before 13 [activity], when given, is
     * recreated so its [wrap]ped context takes the language.
     */
    public fun select(choice: AppLanguageChoice, activity: Activity? = null) {
        val tags = choice.preferredTags
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.getSystemService(LocaleManager::class.java).applicationLocales =
                tags?.let { LocaleList.forLanguageTags(it.joinToString(",")) } ?: LocaleList.getEmptyLocaleList()
            return
        }
        preferences(context).edit().apply {
            if (tags == null) remove(KEY) else putString(KEY, tags.joinToString(","))
        }.apply()
        activity?.recreate()
    }

    public companion object {
        private const val PREFERENCES = "com.opencapture.opencine.app_language"
        private const val KEY = "tags"

        /**
         * [base] with the saved language before Android 13, for an activity's
         * `attachBaseContext`. From 13 the system applies the per-app language itself and [base]
         * is returned unchanged.
         */
        public fun wrap(base: Context): Context {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) return base
            val tags = preferences(base).getString(KEY, null)?.takeIf { it.isNotEmpty() } ?: return base
            val configuration = Configuration(base.resources.configuration)
            configuration.setLocales(LocaleList.forLanguageTags(tags))
            return base.createConfigurationContext(configuration)
        }

        /**
         * The language tags an app's `locale-config` resource lists ([xml], such as
         * `R.xml.locales_config`, the file `android:localeConfig` names): the languages it ships,
         * so the picker and Android Settings offer the same list.
         */
        public fun localeConfigTags(context: Context, @XmlRes xml: Int): List<String> {
            val tags = mutableListOf<String>()
            context.resources.getXml(xml).use { parser ->
                while (parser.next() != XmlPullParser.END_DOCUMENT) {
                    if (parser.eventType != XmlPullParser.START_TAG || parser.name != "locale") continue
                    parser.getAttributeValue(ANDROID_NAMESPACE, "name")?.let(tags::add)
                }
            }
            return tags
        }

        private const val ANDROID_NAMESPACE = "http://schemas.android.com/apk/res/android"

        private fun preferences(context: Context) =
            context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

        private fun savedTags(context: Context): List<String>? {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val locales = context.getSystemService(LocaleManager::class.java).applicationLocales
                return if (locales.isEmpty) null else locales.toLanguageTags().split(",")
            }
            return preferences(context).getString(KEY, null)?.split(",")
        }
    }
}
