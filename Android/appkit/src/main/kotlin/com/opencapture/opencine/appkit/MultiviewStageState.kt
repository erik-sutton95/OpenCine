package com.opencapture.opencine.appkit

import android.content.SharedPreferences
import androidx.compose.foundation.layout.Box
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.layout
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import com.opencapture.monitorui.MonitorGuideAspect
import com.opencapture.monitorui.MonitorGuideFamily
import com.opencapture.monitorui.MonitorToolUsageState
import com.opencapture.monitorui.MultiviewArrangement
import com.opencapture.monitorui.MultiviewPresentationLayout
import org.json.JSONArray
import org.json.JSONObject

/** Stable presentation values, independent of camera membership and network cleanup. */
public enum class MultiviewStageLayout(public val rawValue: String) {
    GRID("2 × 2 grid"), CENTER_STAGE("Center stage"), SIDE_BY_SIDE("Side by side"),
    GRID_3X2("3 × 2 grid"), GRID_4X2("4 × 2 grid");

    public val arrangement: MultiviewArrangement
        get() = when (this) {
            GRID -> MultiviewArrangement.GRID
            CENTER_STAGE -> MultiviewArrangement.CENTER_STAGE
            SIDE_BY_SIDE -> MultiviewArrangement.SIDE_BY_SIDE
            GRID_3X2 -> MultiviewArrangement.GRID_3X2
            GRID_4X2 -> MultiviewArrangement.GRID_4X2
        }

    /** A stable name for test tags (`multiview.layout.<key>`). */
    public val key: String
        get() = when (this) {
            GRID -> "grid"
            CENTER_STAGE -> "centerStage"
            SIDE_BY_SIDE -> "sideBySide"
            GRID_3X2 -> "grid3x2"
            GRID_4X2 -> "grid4x2"
        }

    /** The layout picker's name. */
    public val title: String
        get() = when (this) {
            GRID -> "2 × 2"
            CENTER_STAGE -> "Center stage"
            SIDE_BY_SIDE -> "Side by side"
            GRID_3X2 -> "3 × 2"
            GRID_4X2 -> "4 × 2"
        }

    public companion object {
        public fun of(arrangement: MultiviewArrangement): MultiviewStageLayout = when (arrangement) {
            MultiviewArrangement.GRID -> GRID
            MultiviewArrangement.CENTER_STAGE -> CENTER_STAGE
            MultiviewArrangement.SIDE_BY_SIDE -> SIDE_BY_SIDE
            MultiviewArrangement.GRID_3X2 -> GRID_3X2
            MultiviewArrangement.GRID_4X2 -> GRID_4X2
        }

        /**
         * The layouts a stage of [slots] offers, in picker order. A grid larger than the stage is
         * not offered: 3 x 2 needs more than four slots and 4 x 2 more than six.
         */
        public fun offered(slots: Int): List<MultiviewStageLayout> =
            listOf(CENTER_STAGE, SIDE_BY_SIDE, GRID, GRID_3X2, GRID_4X2).filter {
                when (it) {
                    GRID_3X2 -> slots > 4
                    GRID_4X2 -> slots > 6
                    else -> true
                }
            }
    }
}

public data class MultiviewStagePreferences(
    public val layout: MultiviewStageLayout = MultiviewStageLayout.CENTER_STAGE,
    public val selected: Int = 0,
    public val fill: Boolean = false,
    public val clean: Boolean = false,
    public val toolsExpanded: Boolean = false,
    public val toolUsage: MonitorToolUsageState = MonitorToolUsageState(),
    /** The slot at each position, from the operator's drags; empty is slot order. */
    public val order: List<Int> = emptyList(),
    /** GUIDES: frame lines on every tile, for [guideRatios], masked outside when [guideMask]. */
    public val guides: Boolean = false,
    public val guideRatios: Set<MonitorGuideAspect> = setOf(MonitorGuideAspect.CINEMA),
    /** The guides menu's ratio family. */
    public val guideFamily: MonitorGuideFamily = MonitorGuideFamily.FILM,
    public val guideMask: Boolean = false,
    /** FALSE: false color on every tile the app paints. */
    public val falseColor: Boolean = false,
    /** AUDIO: a meter on every tile with levels. On by default: a dead B-cam mic shows at once. */
    public val audioMeters: Boolean = true,
) {
    public fun encode(): String = JSONObject()
        .put("layout", layout.rawValue).put("selected", selected).put("fill", fill)
        .put("clean", clean).put("toolsExpanded", toolsExpanded)
        .put("toolUsage", encodeMonitorToolUsage(toolUsage))
        .apply { if (order.isNotEmpty()) put("order", JSONArray(order)) }
        .put("guides", guides)
        .put("guideRatios", JSONArray(guideRatios.map { it.label }.sorted()))
        .put("guideFamily", guideFamily.label).put("guideMask", guideMask)
        .put("falseColor", falseColor).put("audioMeters", audioMeters)
        .toString()

    public companion object {
        public fun decode(raw: String): MultiviewStagePreferences? = try {
            val obj = JSONObject(raw)
            MultiviewStagePreferences(
                layout = if (obj.has("layout")) MultiviewStageLayout.entries.first { it.rawValue == obj.getString("layout") }
                    else MultiviewStageLayout.CENTER_STAGE,
                selected = if (obj.has("selected")) obj.getInt("selected") else 0,
                fill = if (obj.has("fill")) obj.getBoolean("fill") else false,
                clean = if (obj.has("clean")) obj.getBoolean("clean") else false,
                toolsExpanded = if (obj.has("toolsExpanded")) obj.getBoolean("toolsExpanded") else false,
                toolUsage = if (obj.has("toolUsage")) decodeMonitorToolUsage(obj.getJSONObject("toolUsage"))
                    else MonitorToolUsageState(),
                order = obj.optJSONArray("order")?.let { array -> List(array.length()) { array.getInt(it) } }
                    ?: emptyList(),
                guides = obj.optBoolean("guides", false),
                // A ratio this build does not know is dropped, never the whole store.
                guideRatios = obj.optJSONArray("guideRatios")?.let { array ->
                    List(array.length()) { array.getString(it) }
                        .mapNotNull { raw -> MonitorGuideAspect.entries.firstOrNull { it.label == raw } }.toSet()
                } ?: setOf(MonitorGuideAspect.CINEMA),
                guideFamily = if (obj.has("guideFamily")) MonitorGuideFamily.fromPersisted(obj.getString("guideFamily"))
                    else MonitorGuideFamily.FILM,
                guideMask = obj.optBoolean("guideMask", false),
                falseColor = obj.optBoolean("falseColor", false),
                audioMeters = obj.optBoolean("audioMeters", true),
            )
        } catch (_: Exception) { null }
    }
}

/** The coordinator owns this state; transient editors, popups and sessions never enter it. */
public class MultiviewStageState(private val slotCount: Int) {
    init { require(slotCount > 0) }
    public var preferences: MultiviewStagePreferences by mutableStateOf(MultiviewStagePreferences())
        private set
    private var save: ((MultiviewStagePreferences) -> Boolean)? = null
    private var hasStoredPreferences = false

    public var layout: MultiviewStageLayout
        get() = preferences.layout
        set(value) { update(preferences.copy(layout = value)) }
    public var selected: Int
        get() = preferences.selected
        set(value) { update(preferences.copy(selected = value)) }
    public var fill: Boolean
        get() = preferences.fill
        set(value) { update(preferences.copy(fill = value)) }
    public var clean: Boolean
        get() = preferences.clean
        set(value) { update(preferences.copy(clean = value)) }
    public var toolsExpanded: Boolean
        get() = preferences.toolsExpanded
        set(value) { update(preferences.copy(toolsExpanded = value)) }
    public var guides: Boolean
        get() = preferences.guides
        set(value) { update(preferences.copy(guides = value)) }
    public val guideRatios: Set<MonitorGuideAspect> get() = preferences.guideRatios
    public var guideFamily: MonitorGuideFamily
        get() = preferences.guideFamily
        set(value) { update(preferences.copy(guideFamily = value)) }
    public var guideMask: Boolean
        get() = preferences.guideMask
        set(value) { update(preferences.copy(guideMask = value)) }
    public var falseColor: Boolean
        get() = preferences.falseColor
        set(value) { update(preferences.copy(falseColor = value)) }
    public var audioMeters: Boolean
        get() = preferences.audioMeters
        set(value) { update(preferences.copy(audioMeters = value)) }

    /** The GUIDES tool: off, or on with the chosen ratios (2.39:1 when none is left). */
    public fun toggleGuides() {
        val on = !preferences.guides
        val ratios = if (on && preferences.guideRatios.isEmpty()) setOf(MonitorGuideAspect.CINEMA) else preferences.guideRatios
        update(preferences.copy(guides = on, guideRatios = ratios))
    }

    /**
     * A ratio in the guides menu, as Live View's: several may show at once, and the last one off
     * turns guides off.
     */
    public fun toggleGuide(ratio: MonitorGuideAspect) {
        val ratios = if (ratio in preferences.guideRatios) preferences.guideRatios - ratio else preferences.guideRatios + ratio
        update(preferences.copy(guideRatios = ratios, guides = ratios.isNotEmpty()))
    }
    public var toolUsage: MonitorToolUsageState
        get() = preferences.toolUsage
        set(value) { update(preferences.copy(toolUsage = value)) }

    /** The slot at each position: the operator's drag order, slot order until the first drag. */
    public val order: List<Int>
        get() = MultiviewPresentationLayout.positions(preferences.order, slotCount)

    /** Where [slot] is shown, counted from the first tile. */
    public fun position(slot: Int): Int = order.indexOf(slot).takeIf { it >= 0 } ?: slot

    /**
     * The letter on a slot's tile. It follows the position, so dragging the B camera into the
     * second tile makes it B.
     */
    public fun letter(slot: Int): String = MultiviewTile.letter(position(slot))

    /** The layouts this stage offers, in picker order. */
    public val layouts: List<MultiviewStageLayout>
        get() = MultiviewStageLayout.offered(slotCount)

    /** Whether [layout] has a tile for each of [cameras] cameras. */
    public fun fits(layout: MultiviewStageLayout, cameras: Int): Boolean =
        layout.arrangement.capacity(slotCount) >= cameras

    /** The slots the layout shows, in position order. */
    public val shownSlots: List<Int>
        get() = order.take(layout.arrangement.capacity(slotCount))

    /** A drag: [slot] trades places with the slot at [position] (a camera or an empty tile). */
    public fun move(slot: Int, position: Int) {
        val next = order.toMutableList()
        val from = next.indexOf(slot)
        if (from < 0 || position !in next.indices || from == position) return
        next[from] = next[position]
        next[position] = slot
        update(preferences.copy(order = next))
    }

    /** The layout picker: [layout], with every camera in [occupied] kept on a tile. */
    public fun choose(layout: MultiviewStageLayout, occupied: Set<Int>) {
        update(revealing(occupied, preferences.copy(layout = layout)))
    }

    /**
     * Keeps every camera in [occupied] on screen: a layout too small for them gives way to the
     * smallest grid that fits (Center stage past that), and a camera at a hidden position trades
     * places with the first empty tile shown. The selection stays on a shown tile.
     */
    public fun reveal(occupied: Set<Int>) {
        update(revealing(occupied, preferences))
    }

    private fun revealing(occupied: Set<Int>, value: MultiviewStagePreferences): MultiviewStagePreferences {
        val cameras = occupied.filter { it in 0 until slotCount }.toSet()
        val layout = if (fits(value.layout, cameras.size)) value.layout else
            listOf(MultiviewStageLayout.GRID, MultiviewStageLayout.GRID_3X2, MultiviewStageLayout.GRID_4X2)
                .firstOrNull { it in layouts && fits(it, cameras.size) } ?: MultiviewStageLayout.CENTER_STAGE
        val order = MultiviewPresentationLayout.positions(value.order, slotCount).toMutableList()
        val capacity = layout.arrangement.capacity(slotCount)
        for (position in capacity until slotCount) {
            if (order[position] !in cameras) continue
            val free = (0 until capacity).firstOrNull { order[it] !in cameras } ?: break
            val slot = order[position]
            order[position] = order[free]
            order[free] = slot
        }
        val shown = order.take(capacity)
        val selected = if (value.selected in shown) value.selected
            else shown.firstOrNull { it in cameras } ?: order[0]
        return value.copy(layout = layout, order = order, selected = selected)
    }

    public fun attachPersistence(load: () -> MultiviewStagePreferences?, save: (MultiviewStagePreferences) -> Boolean) {
        this.save = save
        load()?.let {
            preferences = normalized(it)
            hasStoredPreferences = true
        }
    }

    /** A deployed app's old journal may seed presentation once, never overwrite a newer store. */
    public fun importLegacy(value: MultiviewStagePreferences) {
        if (!hasStoredPreferences) update(value)
    }

    private fun normalized(value: MultiviewStagePreferences): MultiviewStagePreferences {
        // Slot order is stored as no order, so a stage nobody rearranged keeps saving the same.
        val order = MultiviewPresentationLayout.positions(value.order, slotCount)
        return value.copy(
            selected = value.selected.coerceIn(0, slotCount - 1),
            order = if (order == (0 until slotCount).toList()) emptyList() else order,
        )
    }

    private fun update(value: MultiviewStagePreferences) {
        val next = normalized(value)
        if (next == preferences) return
        preferences = next
        if (save?.invoke(next) == true) hasStoredPreferences = true
    }
}

/** The app supplies its existing preference domain and a presentation-only key. */
public class MultiviewStagePreferencesStore(private val storage: SharedPreferences, private val key: String) {
    init { require(key.isNotEmpty()) }
    public fun load(): MultiviewStagePreferences? = storage.getString(key, null)?.let(MultiviewStagePreferences::decode)
    public fun save(value: MultiviewStagePreferences): Boolean = storage.edit().putString(key, value.encode()).commit()
}

internal val LocalMultiviewStageState = staticCompositionLocalOf<MultiviewStageState?> { null }

/** Additive composition scope: the existing stage function and its JVM signature stay intact. */
@Composable
public fun MultiviewStageStateProvider(state: MultiviewStageState, content: @Composable () -> Unit) {
    CompositionLocalProvider(LocalMultiviewStageState provides state, content = content)
}

public enum class MultiviewNetworkRestore {
    NONE, CAMERA_NETWORKS;
    public val closeQuestion: String
        get() = when (this) {
            NONE -> "Close Multiview? Recording continues."
            CAMERA_NETWORKS -> "Close Multiview and return cameras to their own Wi-Fi? Recording continues."
        }

    /** What the stage shows while it closes. */
    public val closingProgress: String
        get() = when (this) {
            NONE -> "Closing Multiview\u2026"
            CAMERA_NETWORKS -> "Returning cameras to their Wi-Fi\u2026"
        }
    public companion object {
        public const val CLOSE_ACTION: String = "Close monitoring"
    }
}

public val LocalMultiviewStageVisible: androidx.compose.runtime.ProvidableCompositionLocal<Boolean> = staticCompositionLocalOf { true }

/** Keeps the actual stage composed and measured while a borrowed monitor covers it. */
@Composable
public fun MultiviewStageVisibility(visible: Boolean, content: @Composable () -> Unit) {
    CompositionLocalProvider(
        LocalMultiviewStageVisible provides visible,
        com.opencapture.monitorui.LocalMonitorAssistVisible provides visible,
    ) {
    Box(Modifier.then(if (visible) Modifier else Modifier.clearAndSetSemantics { })
        .layout { measurable, constraints ->
            val placeable = measurable.measure(constraints)
            layout(placeable.width, placeable.height) {
                if (visible) placeable.place(0, 0)
            }
        }) { content() }
    }
}

/** Working host adapters. Absent scope preserves legacy behavior; explicit empty scope offers no tools. */
public class MultiviewStageServices(
    public val availability: MultiviewToolAvailability,
    public val configureLUT: ((Int) -> Unit)? = null,
    /** The host derives each member's look from its reported source (Auto LUT), not an operator
     *  selection. It names the group LUT toggle; it grants no capability. */
    public val automaticLUT: Boolean = false,
    /** Opens the host's timecode jam panel (the TC tool); null offers none. */
    public val openTimecodeJam: (() -> Unit)? = null,
)

internal val LocalMultiviewStageServices = staticCompositionLocalOf<MultiviewStageServices?> { null }

/** Adds current capability-derived services without changing the stage's existing JVM callable forms. */
@Composable
public fun MultiviewStageServicesProvider(services: MultiviewStageServices, content: @Composable () -> Unit) {
    CompositionLocalProvider(LocalMultiviewStageServices provides services, content = content)
}
