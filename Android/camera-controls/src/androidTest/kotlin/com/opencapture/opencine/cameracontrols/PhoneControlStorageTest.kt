package com.opencapture.opencine.cameracontrols

import android.content.Context
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class PhoneControlStorageTest {
    @Test fun savedMovesAreScopedToTheHostStorePrefixAndSelectedCamera() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val storage = context.getSharedPreferences("test.motion", Context.MODE_PRIVATE)
        val take = "0,0,0,1\n1,2,3,1"
        storage.edit().putString("first.A", take).apply()
        try {
            val first = TeachRepeatController(context, storage, "first.") { null }
            first.open("A")
            assertEquals(1.0, first.saved?.duration)
            first.open("B")
            assertNull(first.saved)
            val second = TeachRepeatController(context, storage, "second.") { null }
            second.open("A")
            assertNull(second.saved)
        } finally {
            storage.edit().remove("first.A").apply()
        }
    }
}
