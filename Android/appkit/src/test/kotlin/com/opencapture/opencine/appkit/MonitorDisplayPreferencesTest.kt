package com.opencapture.opencine.appkit

import android.content.SharedPreferences
import com.opencapture.opencine.media.MonitorRotationOverride
import java.lang.reflect.Proxy
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.json.JSONObject

class MonitorDisplayPreferencesTest {
    private val identifiers = listOf(
        "statusBar", "toolBar", "cameraValues", "lockButton", "batteries", "railRecord",
        "railMedia", "railSettings", "zoomChip", "gimbalStick", "focusBox", "recReadout",
        "timecode", "format", "codec", "color", "storage", "fps", "focusAccessory",
    )
    private val legacyIdentifiers = identifiers - "codec" - "focusAccessory"
    private val keys = MonitorDisplayPreferences.Keys("legacy.live", "legacy.clean")

    @Test fun legacySectionOrderAndLiveCleanDefaultsStayStable() {
        assertEquals(identifiers, MonitorDisplaySection.entries.map { it.key })
        assertEquals(listOf("LIVE", "CLEAN", "COMMAND"), MonitorDisplayMode.entries.map { it.name })
        assertEquals(listOf("DISP 1 · Live", "DISP 2 · Clean", "DISP 3 · Command"),
            MonitorDisplayMode.entries.map { it.settingsTitle })
        assertEquals("Face Box", MonitorDisplaySection.FOCUS_BOX.title)
        for (mode in listOf(MonitorDisplayMode.LIVE, MonitorDisplayMode.CLEAN)) {
            assertEquals(MonitorDisplaySection.entries, MonitorDisplayChrome.configurableSections(mode))
        }
        assertEquals(listOf("lockButton", "batteries", "railRecord", "railMedia", "railSettings"),
            MonitorDisplayChrome.configurableSections(MonitorDisplayMode.COMMAND).map { it.key })
        assertTrue(MonitorDisplaySection.entries.all(MonitorDisplayChrome.liveDefaults::isVisible))
        assertEquals(listOf("statusBar", "toolBar", "cameraValues", "lockButton", "focusAccessory"),
            MonitorDisplaySection.entries.filter { !MonitorDisplayChrome.cleanDefaults.isVisible(it) }.map { it.key })
    }

    @Test fun chromeEncodingKeepsEveryKeyAndFalseValues() {
        val encoded = MonitorDisplayChrome.cleanDefaults.toJson()
        val obj = JSONObject(encoded)
        assertEquals(identifiers.toSet(), obj.keys().asSequence().toSet())
        assertFalse(obj.getBoolean("statusBar"))
        assertTrue(obj.getBoolean("focusBox"))
        assertEquals(MonitorDisplayChrome.cleanDefaults,
            MonitorDisplayChrome.fromJson(encoded, MonitorDisplayChrome.liveDefaults))
    }

    /** A layout saved before the codec chip existed keeps every choice and shows the chip. */
    @Test fun layoutSavedBeforeTheCodecSectionStillDecodes() {
        val memory = DisplayPreferencesMemory()
        memory.values[keys.clean] = JSONObject(legacyIdentifiers.associateWith { true }).put("statusBar", false).toString()
        val decoded = MonitorDisplayPreferences(memory.storage, keys).clean
        assertTrue(!decoded.statusBar && decoded.codec && decoded.focusBox && decoded.lockButton)
    }

    /** A layout saved before the Focus Panel existed takes its mode's default: on in Live, off in Clean. */
    @Test fun layoutSavedBeforeTheFocusPanelTakesItsModeDefault() {
        val memory = DisplayPreferencesMemory()
        val legacy = JSONObject((legacyIdentifiers + "codec").associateWith { true }).put("statusBar", false).toString()
        memory.values[keys.live] = legacy
        memory.values[keys.clean] = legacy
        val store = MonitorDisplayPreferences(memory.storage, keys)
        assertTrue(store.live.focusAccessory)
        assertFalse(store.clean.focusAccessory)
        assertTrue(!store.live.statusBar && !store.clean.statusBar && store.clean.focusBox)
        store.clean = store.clean.toggling(MonitorDisplaySection.FOCUS_ACCESSORY)
        assertTrue(MonitorDisplayPreferences(memory.storage, keys).clean.focusAccessory)
    }

    @Test fun absentLayoutsReadWithoutWritingAndExplicitOffSurvivesReload() {
        val memory = DisplayPreferencesMemory()
        val store = MonitorDisplayPreferences(memory.storage, keys)
        assertEquals(MonitorDisplayChrome.liveDefaults, store.live)
        assertEquals(MonitorDisplayChrome.cleanDefaults, store.clean)
        assertEquals(MonitorDisplayChrome.liveDefaults, store.command)
        assertTrue(memory.values.isEmpty())
        store.live = store.live.toggling(MonitorDisplaySection.STATUS_BAR)
        assertEquals(MonitorDisplayChrome.cleanDefaults, store.clean)
        store.clean = store.clean.toggling(MonitorDisplaySection.STATUS_BAR)
        val reloaded = MonitorDisplayPreferences(memory.storage, keys)
        assertFalse(reloaded.live.statusBar)
        assertTrue(reloaded.clean.statusBar)
        assertEquals(setOf(keys.live, keys.clean), memory.values.keys)
    }

    @Test fun incompleteChromeRetainsExistingPlatformFallbackWithoutRewriting() {
        val memory = DisplayPreferencesMemory()
        val incomplete = "{\"statusBar\":true}"
        val malformed = "invalid JSON"
        memory.values[keys.clean] = incomplete
        memory.values[keys.live] = malformed
        val store = MonitorDisplayPreferences(memory.storage, keys)
        // Existing Android JSON preserves supplied fields; Apple rejects a missing Codable field.
        assertEquals(MonitorDisplayChrome.cleanDefaults.copy(statusBar = true), store.clean)
        assertEquals(MonitorDisplayChrome.liveDefaults, store.live)
        assertEquals(incomplete, memory.values[keys.clean])
        assertEquals(malformed, memory.values[keys.live])
    }

    @Test fun appStorageAndKeyNamespacesStayIndependent() {
        val firstMemory = DisplayPreferencesMemory()
        val secondMemory = DisplayPreferencesMemory()
        val first = MonitorDisplayPreferences(firstMemory.storage, keys)
        val second = MonitorDisplayPreferences(secondMemory.storage, keys)
        val third = MonitorDisplayPreferences(firstMemory.storage,
            MonitorDisplayPreferences.Keys("other.live", "other.clean"))
        first.live = MonitorDisplayChrome.cleanDefaults
        third.clean = MonitorDisplayChrome.liveDefaults
        assertEquals(MonitorDisplayChrome.cleanDefaults, first.live)
        assertEquals(MonitorDisplayChrome.cleanDefaults, first.clean)
        assertEquals(MonitorDisplayChrome.liveDefaults, second.live)
        assertEquals(MonitorDisplayChrome.cleanDefaults, second.clean)
        assertEquals(MonitorDisplayChrome.liveDefaults, third.live)
        assertEquals(MonitorDisplayChrome.liveDefaults, third.clean)
    }

    /**
     * The REC border is on until the operator turns it off, under the app's own key. An app that names
     * no key keeps it on, offers no switch and writes nothing (Swift twin).
     */
    @Test fun recordingBorderIsOnByDefaultAndStoredOnlyUnderTheAppsKey() {
        val memory = DisplayPreferencesMemory()
        val stored = MonitorDisplayPreferences(memory.storage,
            MonitorDisplayPreferences.Keys("live", "clean", recordingBorder = "monitor.recordingBorder"))
        assertTrue(stored.offersRecordingBorder)
        assertTrue(stored.recordingBorder)
        stored.recordingBorder = false
        assertEquals("false", memory.values["monitor.recordingBorder"])
        assertFalse(MonitorDisplayPreferences(memory.storage,
            MonitorDisplayPreferences.Keys("live", "clean", recordingBorder = "monitor.recordingBorder")).recordingBorder)

        val keyless = MonitorDisplayPreferences(memory.storage, MonitorDisplayPreferences.Keys("live", "clean"))
        assertFalse(keyless.offersRecordingBorder)
        keyless.recordingBorder = false
        assertTrue(keyless.recordingBorder)
        assertEquals(setOf("monitor.recordingBorder"), memory.values.keys)
    }

    /** #474: Touch AF and the device battery chip are on until turned off, each under the app's own key (Swift twin). */
    @Test fun touchFocusAndDeviceBatteryAreOnByDefaultAndStoredOnlyUnderTheAppsKeys() {
        val memory = DisplayPreferencesMemory()
        val keys = MonitorDisplayPreferences.Keys("live", "clean", touchFocus = "monitor.touchFocus",
            deviceBattery = "monitor.deviceBattery")
        val stored = MonitorDisplayPreferences(memory.storage, keys)
        assertTrue(stored.offersTouchFocus && stored.offersDeviceBattery)
        assertTrue(stored.touchFocus && stored.deviceBattery)
        stored.touchFocus = false
        stored.deviceBattery = false
        assertEquals("false", memory.values["monitor.touchFocus"])
        assertEquals("false", memory.values["monitor.deviceBattery"])
        val reread = MonitorDisplayPreferences(memory.storage, keys)
        assertFalse(reread.touchFocus || reread.deviceBattery)

        val keyless = MonitorDisplayPreferences(memory.storage, MonitorDisplayPreferences.Keys("l2", "c2"))
        assertFalse(keyless.offersTouchFocus || keyless.offersDeviceBattery)
        keyless.touchFocus = false
        keyless.deviceBattery = false
        assertTrue(keyless.touchFocus && keyless.deviceBattery)
        assertEquals(setOf("monitor.touchFocus", "monitor.deviceBattery"), memory.values.keys)
    }

    /** #468: the rotation override is Auto by default, stored under the app's key; unknown reads as Auto. */
    @Test fun feedRotationIsAutoByDefaultAndStoredOnlyUnderTheAppsKey() {
        val memory = DisplayPreferencesMemory()
        val keys = MonitorDisplayPreferences.Keys("live", "clean", feedRotation = "monitor.feedRotation")
        val stored = MonitorDisplayPreferences(memory.storage, keys)
        assertTrue(stored.offersFeedRotation)
        assertEquals(MonitorRotationOverride.AUTO, stored.feedRotation)
        stored.feedRotation = MonitorRotationOverride.UPSIDE_DOWN
        assertEquals("upsideDown", memory.values["monitor.feedRotation"])
        assertEquals(MonitorRotationOverride.UPSIDE_DOWN, MonitorDisplayPreferences(memory.storage, keys).feedRotation)
        memory.values["monitor.feedRotation"] = "sideways"
        assertEquals(MonitorRotationOverride.AUTO, MonitorDisplayPreferences(memory.storage, keys).feedRotation)

        val keyless = MonitorDisplayPreferences(memory.storage, MonitorDisplayPreferences.Keys("l2", "c2"))
        assertFalse(keyless.offersFeedRotation)
        keyless.feedRotation = MonitorRotationOverride.CLOCKWISE
        assertEquals(MonitorRotationOverride.AUTO, keyless.feedRotation)
        assertEquals(setOf("monitor.feedRotation"), memory.values.keys)
    }
}

/** Real SharedPreferences calls with isolated string storage (booleans as their text), no native test host. */
internal class DisplayPreferencesMemory {
    val values = mutableMapOf<String, String>()
    val storage: SharedPreferences = Proxy.newProxyInstance(
        SharedPreferences::class.java.classLoader, arrayOf(SharedPreferences::class.java),
    ) { _, method, arguments ->
        when (method.name) {
            "getString" -> values[arguments!![0] as String] ?: arguments[1]
            "getBoolean" -> values[arguments!![0] as String]?.toBooleanStrict() ?: arguments[1]
            "edit" -> editor()
            else -> error("Unexpected preferences call: ${method.name}")
        }
    } as SharedPreferences

    private fun editor(): SharedPreferences.Editor {
        val changes = mutableMapOf<String, String>()
        return Proxy.newProxyInstance(
            SharedPreferences.Editor::class.java.classLoader, arrayOf(SharedPreferences.Editor::class.java),
        ) { proxy, method, arguments ->
            when (method.name) {
                "putString" -> { changes[arguments!![0] as String] = arguments[1] as String; proxy }
                "putBoolean" -> { changes[arguments!![0] as String] = (arguments[1] as Boolean).toString(); proxy }
                "apply" -> { values.putAll(changes); null }
                else -> error("Unexpected editor call: ${method.name}")
            }
        } as SharedPreferences.Editor
    }
}
