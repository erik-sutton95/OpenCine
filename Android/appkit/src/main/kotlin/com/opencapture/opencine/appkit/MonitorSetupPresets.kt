package com.opencapture.opencine.appkit

import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.opencapture.monitorui.MonitorAssistTool
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * One saved monitor setup: a name and the saved text of each part it holds (view assists, LUT,
 * guides, scopes and peaking, layouts, tool bar and panel places). It never holds a camera value
 * or the recording format, so applying one sends nothing to the camera.
 *
 * Swift twin: `MonitorSetupPreset` in `OpenCineAppKit`, same names.
 */
public data class MonitorSetupPreset(
    public val id: String,
    public val name: String,
    /** Each part's saved text, by [MonitorSetupPart.key]. A part the app no longer composes is kept
     * but not applied; a part the preset lacks leaves that piece of the monitor as it is. */
    public val parts: Map<String, String>,
)

/**
 * One piece of the monitor a preset saves and puts back. Shared owners supply their own parts
 * ([MonitorOperatorSessionModel.setupParts]); an app adds its own, such as its LUT selection.
 * [capture] returns null when there is nothing to save.
 */
public class MonitorSetupPart(
    public val key: String,
    public val capture: () -> String?,
    public val apply: (String) -> Unit,
    /** Short labels for the preset's one-line summary, read from the saved text. */
    public val summary: (String) -> List<String> = { emptyList() },
) {
    init { require(key.isNotEmpty()) }
}

/** The monitor preset part keys the shared owners use. Swift twin: `MonitorSetupPartKeys`. */
public object MonitorSetupPartKeys {
    public const val ASSIST: String = "assist"
    public const val CLEAN_PINS: String = "cleanPins"
    public const val PANELS: String = "panels"
    public const val TOOL_BAR: String = "toolBar"
    public const val LOOK: String = "look"
    /** [MonitorInterfaceLayoutModel]: the readout tiles shown and the camera values size. */
    public const val INTERFACE: String = "interface"
    public fun display(mode: MonitorDisplayMode): String = "display.${mode.name.lowercase()}"
}

/** Operator copy for monitor presets. Swift twin: `MonitorSetupPresetCopy`. */
public object MonitorSetupPresetCopy {
    public const val TITLE: String = "Monitor Presets"
    public const val HELP: String =
        "Save this monitor's setup: view assists, LUT, guides, scopes and peaking, layouts, tool bar and panel places. Applying a preset never changes the camera or its recording format."
    public const val SAVE_NEW: String = "Save New Preset"
    public const val SAVE_OVER: String = "Save to Preset"
    public const val RENAME: String = "Rename"
    public const val DELETE: String = "Delete"
    public const val APPLY: String = "Apply"
    public const val EMPTY: String = "No monitor presets yet. Save one to switch the whole setup in one tap."
    public const val ROW_HELP: String = "Tap to apply. Touch and hold to save over, rename or delete."
    public const val NAME_LIMIT: Int = 40

    public fun suggestedName(number: Int): String = "Preset $number"
    public fun applied(name: String): String = "Applied $name."
    public fun saved(name: String): String = "Saved $name."
    public fun deleteMessage(name: String): String =
        "$name is removed from this device. The monitor and the camera are unchanged."

    /** One line naming what a preset holds, from its parts' labels: "LUT · PEAK · WAVE". */
    public fun summary(labels: List<String>): String =
        if (labels.isEmpty()) "No view assists on" else labels.joinToString(" · ")

    /** A trimmed, single-line name of at most [NAME_LIMIT] characters; null when nothing is left. */
    public fun normalizedName(raw: String): String? {
        val line = raw.lines().filter { it.isNotEmpty() }.joinToString(" ").trim()
        return if (line.isEmpty()) null else line.take(NAME_LIMIT)
    }
}

/**
 * The saved presets, as one JSON list under the app's [key] in its own [storage]. Reading absent or
 * malformed data gives an empty list and never rewrites the stored value.
 * Swift twin: `MonitorSetupPresetStore` over `UserDefaults`.
 */
public class MonitorSetupPresetStore(private val storage: SharedPreferences, private val key: String) {
    init { require(key.isNotEmpty()) }

    public fun load(): List<MonitorSetupPreset> {
        val raw = storage.getString(key, null) ?: return emptyList()
        return runCatching {
            val list = JSONArray(raw)
            (0 until list.length()).map { index ->
                val obj = list.getJSONObject(index)
                val parts = obj.getJSONObject("parts")
                MonitorSetupPreset(obj.getString("id"), obj.getString("name"),
                    parts.keys().asSequence().associateWith { parts.getString(it) })
            }
        }.getOrDefault(emptyList())
    }

    public fun save(presets: List<MonitorSetupPreset>) {
        val list = JSONArray()
        for (preset in presets) {
            val parts = JSONObject()
            preset.parts.forEach { (key, text) -> parts.put(key, text) }
            list.put(JSONObject().put("id", preset.id).put("name", preset.name).put("parts", parts))
        }
        storage.edit().putString(key, list.toString()).apply()
    }
}

/**
 * The Display tab's monitor presets: save the monitor's setup as a new preset or over one, apply one
 * in a tap, rename or delete it. It reads and writes only the parts it was given, none of which
 * reaches the camera. Swift twin: `MonitorSetupPresetsModel`.
 */
public class MonitorSetupPresetsModel(
    private val store: MonitorSetupPresetStore,
    private val parts: List<MonitorSetupPart>,
    private val makeId: () -> String = { UUID.randomUUID().toString() },
) {
    init { require(parts.map { it.key }.toSet().size == parts.size) { "part keys must be unique" } }

    public var presets: List<MonitorSetupPreset> by mutableStateOf(store.load())
        private set
    /** The last save or apply, for the card's status line. */
    public var message: String? by mutableStateOf(null)
        private set
    /** Counts applied presets, so a screen holding its own copy of a part (such as the tool bar's ranking)
     * can read it again after an apply. */
    public var appliedCount: Int by mutableStateOf(0)
        private set

    /** The name a new preset takes when the operator gives none: the first free "Preset N". */
    public val suggestedName: String
        get() {
            var number = presets.size + 1
            while (taken(MonitorSetupPresetCopy.suggestedName(number), except = null)) number++
            return MonitorSetupPresetCopy.suggestedName(number)
        }

    /** Saves the monitor as it is now under [name] (the suggested name when blank). A name another
     * preset has gets a number, so every row reads differently. */
    public fun saveNew(name: String): MonitorSetupPreset {
        val preset = MonitorSetupPreset(makeId(), unique(name, except = null), captured())
        presets = presets + preset
        store.save(presets)
        message = MonitorSetupPresetCopy.saved(preset.name)
        return preset
    }

    /** Saves the monitor as it is now over [id], keeping its name and place in the list. */
    public fun saveOver(id: String) {
        val preset = presets.firstOrNull { it.id == id } ?: return
        presets = presets.map { if (it.id == id) it.copy(parts = captured()) else it }
        store.save(presets)
        message = MonitorSetupPresetCopy.saved(preset.name)
    }

    /** Puts every saved part back on the monitor. Parts the preset lacks stay as they are. */
    public fun apply(id: String) {
        val preset = presets.firstOrNull { it.id == id } ?: return
        for (part in parts) preset.parts[part.key]?.let(part.apply)
        appliedCount++
        message = MonitorSetupPresetCopy.applied(preset.name)
    }

    /** A blank name keeps the old one. */
    public fun rename(id: String, name: String) {
        if (presets.none { it.id == id } || MonitorSetupPresetCopy.normalizedName(name) == null) return
        val next = unique(name, except = id)
        presets = presets.map { if (it.id == id) it.copy(name = next) else it }
        store.save(presets)
    }

    public fun delete(id: String) {
        if (presets.none { it.id == id }) return
        presets = presets.filter { it.id != id }
        store.save(presets)
        message = null
    }

    /** The preset's one-line summary from the labels its parts read back. */
    public fun summary(preset: MonitorSetupPreset): String =
        MonitorSetupPresetCopy.summary(parts.flatMap { part -> preset.parts[part.key]?.let(part.summary).orEmpty() })

    private fun captured(): Map<String, String> = buildMap {
        for (part in parts) part.capture()?.let { put(part.key, it) }
    }

    private fun unique(raw: String, except: String?): String {
        val base = MonitorSetupPresetCopy.normalizedName(raw) ?: suggestedName
        if (!taken(base, except)) return base
        var number = 2
        while (taken("$base $number", except)) number++
        return "$base $number"
    }

    private fun taken(name: String, except: String?): Boolean =
        presets.any { it.id != except && it.name.lowercase() == name.lowercase() }
}

/**
 * The monitor preset parts this owner holds: the view assists with their options, guides, peaking,
 * the LUT's arming and exposure and the scope and meter panels' sizes and places; the clean-view
 * pins; and each DISP layout, which includes the tool bar and readouts shown. None is a camera value.
 */
public val MonitorOperatorSessionModel.setupParts: List<MonitorSetupPart>
    get() {
        val assist = assist
        val assistPart = MonitorSetupPart(MonitorSetupPartKeys.ASSIST, capture = { assist.encoded() },
            apply = { assist.restore(it) }, summary = { text ->
                runCatching {
                    val tools = JSONObject(text).optJSONArray("tools") ?: JSONArray()
                    val on = (0 until tools.length()).mapNotNull { MonitorAssistTool.fromPersisted(tools.optString(it)) }.toSet()
                    MonitorAssistTool.entries.filter { it in on }.map { it.chipLabel }
                }.getOrDefault(emptyList())
            })
        val pins = MonitorSetupPart(MonitorSetupPartKeys.CLEAN_PINS,
            capture = { JSONArray(assist.pinned.map { it.name }.sorted()).toString() },
            apply = { text ->
                runCatching {
                    val names = JSONArray(text)
                    assist.restorePins((0 until names.length()).mapNotNull { MonitorAssistTool.fromPersisted(names.optString(it)) }.toSet())
                }
            })
        val layouts = MonitorDisplayMode.entries.map { mode ->
            MonitorSetupPart(MonitorSetupPartKeys.display(mode), capture = { chrome(mode).toJson() }, apply = { text ->
                val chrome = MonitorDisplayChrome.fromJson(text, MonitorDisplayChrome.defaults(mode))
                when (mode) {
                    MonitorDisplayMode.LIVE -> live = chrome
                    MonitorDisplayMode.CLEAN -> clean = chrome
                    MonitorDisplayMode.COMMAND -> command = chrome
                }
            })
        }
        return listOf(assistPart, pins) + layouts
    }

/** The tool bar's order (its usage ranking) as a monitor preset part. Hosts that keep the ranking in
 * state of their own compose a [MonitorSetupPart] over it instead. */
public val MonitorToolUsagePreferences.setupPart: MonitorSetupPart
    get() = MonitorSetupPart(MonitorSetupPartKeys.TOOL_BAR, capture = { encodeMonitorToolUsage(value).toString() },
        apply = { text -> runCatching { value = decodeMonitorToolUsage(JSONObject(text)) } })
