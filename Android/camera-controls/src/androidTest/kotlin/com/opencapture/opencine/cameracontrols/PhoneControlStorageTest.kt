package com.opencapture.opencine.cameracontrols

import android.content.Context
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.opencapture.opencine.vocabulary.GimbalMode
import com.opencapture.opencine.vocabulary.MotionRefusal
import java.lang.reflect.Proxy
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

    /** A refused start names its gate, and the same answer to a second tap is a new notice. A gate
     * the app cannot name keeps the general message. */
    @Test fun aRefusedStartNamesTheGateEveryTime() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val storage = context.getSharedPreferences("test.motion", Context.MODE_PRIVATE)
        val log = mutableListOf<String>()
        val gate = object : TeachRepeatGate {
            override var refusal: MotionRefusal? = MotionRefusal.Mode(GimbalMode.FPV)
            override fun log(event: String) { log += event }
        }
        val controller = TeachRepeatController(context, storage, "refused.", gate) { null }
        controller.open("A")
        // A refused start never reaches the model.
        val model = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(GimbalChromeHost::class.java)) { _, method, _ ->
            error(method.name)
        } as GimbalChromeHost
        repeat(2) { tap ->
            controller.start(model, steer = true)
            assertEquals(MotionRefusal.Mode(GimbalMode.FPV), controller.refusal)
            assertEquals(tap + 1, controller.notice)
        }
        assertEquals(List(2) { "steer refused: mode=FPV" }, log)
        gate.refusal = null
        controller.start(model, steer = true)
        assertNull(controller.refusal)
        assertEquals(R.string.teach_not_ready, controller.message)
    }
}
