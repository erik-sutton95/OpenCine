package com.opencapture.opencine.appkit

import android.content.SharedPreferences
import java.io.File
import org.junit.Rule
import org.junit.rules.TemporaryFolder
import com.opencapture.monitorui.MonitorTeleprompterCopy
import java.lang.reflect.Proxy
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class MonitorTeleprompterModelTest {
    @get:Rule val folder = TemporaryFolder()

    private fun openModel(storage: PrompterPreferencesMemory = PrompterPreferencesMemory(),
        legacy: SharedPreferences? = null): MonitorTeleprompterModel =
        MonitorTeleprompterModel(storage.preferences, "test.", File(folder.root, "reader"), legacy) {
            error("Unexpected network access")
        }

    @Test fun legacyScriptWithNoNameRestoresItsExactOfflineText() {
        val storage = PrompterPreferencesMemory()
        storage.values["script"] = "Legacy text.\nSecond paragraph."
        val model = openModel(legacy = storage.preferences)
        assertFalse("script" in storage.values)
        assertEquals("Legacy text.\nSecond paragraph.", model.script?.text)
        assertEquals("Script", model.script?.name)
        assertFalse(model.playing)
    }

    @Test fun unacceptedLinksAndRouteErrorsLeaveTheOfflineCopyAlone(): Unit = runBlocking {
        var requests = 0
        val model = MonitorTeleprompterModel(PrompterPreferencesMemory().preferences, "test.", File(folder.root, "reader")) {
            requests++
            throw java.io.IOException("Network detail with a private query string")
        }
        model.previewText("Keep this"); assertTrue(model.useCandidate())
        model.previewLink("http://example.org/script.txt")
        assertEquals(0, requests)
        assertEquals(MonitorTeleprompterCopy.invalidLink, model.error)
        model.previewLink("https://example.org/script.txt")
        assertEquals(1, requests)
        assertEquals(MonitorTeleprompterCopy.loadFailed, model.error)
        assertEquals("Keep this", model.script?.text)
    }

    @Test fun savedSpeedRestoresAcrossTheFullSupportedRange() {
        val storage = PrompterPreferencesMemory()
        val model = openModel(storage)
        for (speed in listOf(10f, 28f, 100f, 300f)) {
            model.updateSpeed(speed)
            assertEquals(speed, model.speed)
            assertEquals(speed, openModel(storage).speed)
        }
    }

    @Test fun reopeningDoesNotDecodeReadableMarkdownAgain() {
        val storage = PrompterPreferencesMemory()
        storage.values["script"] = "Say # literally and keep **these words**."
        storage.values["name"] = "presentation.md"
        storage.values["sourceUrl"] = "https://example.com/script.md"
        val model = openModel(legacy = storage.preferences)
        assertEquals("Say # literally and keep **these words**.", model.script?.text)
        assertEquals("https://example.com/script.md", model.script?.sourceUrl)
    }

    @Test fun cancelledAndInvalidImportsPreserveTheSavedScript(): Unit = runBlocking {
        val storage = PrompterPreferencesMemory()
        val model = openModel(storage)
        model.previewText("Current script")
        assertTrue(model.useCandidate())
        model.seek(90.0); model.togglePlayback(); model.pause()
        assertEquals(90.0, model.position)
        model.previewText("Replacement preview")
        assertEquals("Current script", model.script?.text)
        model.cancelImport()
        assertNull(model.candidate)
        model.previewText("   ")
        assertNotNull(model.error)
        assertEquals("Current script", model.script?.text)
        assertEquals("Current script", openModel(storage).script?.text)
    }

    @Test fun useScriptCommitsAnOfflineCopyAndResetsPausedReading(): Unit = runBlocking {
        val model = openModel()
        model.previewText("First script"); assertTrue(model.useCandidate())
        model.seek(120.0); model.togglePlayback()
        model.previewText("Second script")
        assertFalse(model.playing)
        assertEquals(120.0, model.position)
        assertTrue(model.useCandidate())
        assertEquals("Second script", model.script?.text)
        assertEquals(0.0, model.position)
        assertFalse(model.playing)
    }

    @Test fun cancellingAnInflightNativeLoadPreservesTheOfflineCopy(): Unit = runBlocking {
        val model = openModel()
        model.previewText("Current script"); assertTrue(model.useCandidate())
        val started = CompletableDeferred<Unit>()
        val pending = launch {
            model.load {
                started.complete(Unit)
                CompletableDeferred<Unit>().await()
                com.opencapture.monitorui.TeleprompterScript("Replacement", "script.txt")
            }
        }
        started.await()
        assertTrue(model.busy)
        model.cancelImport()
        pending.join()
        assertTrue(pending.isCancelled)
        assertFalse(model.busy)
        assertNull(model.candidate)
        assertNull(model.error)
        assertEquals("Current script", model.script?.text)
    }

    @Test fun explicitSourceReloadRequiresAcceptanceAndFailuresKeepTheOfflineCopy(): Unit = runBlocking {
        val storage = PrompterPreferencesMemory()
        val model = openModel(storage)
        val source = "https://example.com/script.md"
        model.load { com.opencapture.monitorui.TeleprompterScript("Offline script", "script.md", source) }
        assertTrue(model.useCandidate())
        val restored = openModel(storage)
        assertEquals(source, restored.script?.sourceUrl)
        assertFalse(storage.values.values.contains("Offline script"))
        restored.load { throw IllegalStateException("Offline") }
        assertEquals("Offline script", restored.script?.text)
        assertEquals(MonitorTeleprompterCopy.loadFailed, restored.error)
        restored.load { com.opencapture.monitorui.TeleprompterScript("Refreshed script", "script.md", source) }
        assertEquals("Offline script", restored.script?.text)
        assertEquals("Refreshed script", restored.candidate?.text)
        assertTrue(restored.useCandidate())
        assertEquals("Refreshed script", openModel(storage).script?.text)
    }

    @Test fun acceptedCorrectionsRetainPausedReadingPosition(): Unit = runBlocking {
        val model = openModel()
        model.previewText("First script"); assertTrue(model.useCandidate())
        model.seek(120.0); model.togglePlayback()
        model.previewText("Corrected script", edited = true)
        assertTrue(model.useCandidate())
        assertEquals("Corrected script", model.script?.text)
        assertEquals(120.0, model.position)
        assertFalse(model.playing)
    }
}

/** Exercises the public native preference contract, with no Android process or private-state inspection. */
private class PrompterPreferencesMemory {
    val values = mutableMapOf<String, Any>()
    val preferences: SharedPreferences = Proxy.newProxyInstance(SharedPreferences::class.java.classLoader,
        arrayOf(SharedPreferences::class.java)) { _, method, args ->
        when (method.name) {
            "getAll" -> values.toMap()
            "contains" -> values.containsKey(args!![0])
            "getString", "getFloat", "getBoolean" -> values[args!![0] as String] ?: args[1]
            "edit" -> editor()
            else -> error("Unexpected preferences call ${method.name}")
        }
    } as SharedPreferences
    private fun editor(): SharedPreferences.Editor = Proxy.newProxyInstance(SharedPreferences.Editor::class.java.classLoader,
        arrayOf(SharedPreferences.Editor::class.java)) { proxy, method, args ->
        when (method.name) {
            "putString", "putFloat", "putBoolean" -> {
                val key = args!![0] as String
                args[1]?.let { values[key] = it } ?: values.remove(key)
                proxy
            }
            "remove" -> { values.remove(args!![0]); proxy }
            "commit" -> true
            "apply" -> null
            else -> error("Unexpected editor call ${method.name}")
        }
    } as SharedPreferences.Editor
}
