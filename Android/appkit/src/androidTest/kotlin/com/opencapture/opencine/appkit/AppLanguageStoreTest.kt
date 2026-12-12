package com.opencapture.opencine.appkit

import android.os.Build
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.opencapture.monitorui.language.AppLanguageChoice
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test
import org.junit.runner.RunWith

/** S13-001: the per-app language round-trips on the device (Swift twin: AppLanguageStoreTests). */
@RunWith(AndroidJUnit4::class)
class AppLanguageStoreTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val store = AppLanguageStore(context, listOf("en", "de", "ja"))

    @After fun followTheSystemAgain() = store.select(AppLanguageChoice.System)

    @Test fun aChosenLanguageReadsBackAndSystemDefaultClearsIt() {
        store.select(AppLanguageChoice.Language("de"))
        assertEquals(AppLanguageChoice.Language("de"), store.choice)
        store.select(AppLanguageChoice.System)
        assertEquals(AppLanguageChoice.System, store.choice)
    }

    @Test fun beforeAndroid13TheSavedLanguageWrapsTheActivityContext() {
        store.select(AppLanguageChoice.Language("ja"))
        val wrapped = AppLanguageStore.wrap(context)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            assertSame(context, wrapped)
        } else {
            assertEquals("ja", wrapped.resources.configuration.locales[0].language)
        }
    }
}
