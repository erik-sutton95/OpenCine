package com.opencapture.opencine.appkit

import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.roundToInt

/**
 * A camera value tile in the capture strip that the operator can show or hide. A source offers the
 * tiles it reports. Kelvin and tint stay inside White Balance, and dual base inside ISO.
 * Swift twin: `MonitorReadoutTile`.
 */
public enum class MonitorReadoutTile(public val raw: String, public val title: String, public val help: String? = null) {
    MODE("mode", "Mode"),
    APERTURE("aperture", "Aperture"),
    SHUTTER("shutter", "Shutter"),
    ISO("iso", "ISO", "Dual base ISO shows inside this tile."),
    EXPOSURE_COMPENSATION("exposureCompensation", "Exposure Compensation"),
    WHITE_BALANCE("whiteBalance", "White Balance", "Kelvin and tint show inside this tile."),
    FOCUS("focus", "Focus"),
    METERING("metering", "Metering"),
    STABILIZATION("stabilization", "Stabilization"),
    AUDIO("audio", "Audio"),
    PHOTO_TIMER("photoTimer", "Photo Timer"),
    RELEASE_MODE("releaseMode", "Release Mode"),
    PHOTO_QUALITY("photoQuality", "Photo Quality"),
    IMAGE_AREA("imageArea", "Image Area"),
    PICTURE_CONTROL("pictureControl", "Picture Control"),
    ;

    public companion object {
        public fun fromRaw(raw: String): MonitorReadoutTile? = entries.firstOrNull { it.raw == raw }
    }
}

/**
 * The operator's interface choices: the readout tiles hidden in video and in photo, and one interface
 * size for the camera values along the bottom. The record button keeps its size.
 * Swift twin: `MonitorInterfaceLayout`.
 */
public class MonitorInterfaceLayout private constructor(
    public val hiddenVideo: Set<MonitorReadoutTile>,
    public val hiddenPhoto: Set<MonitorReadoutTile>,
    /** Always inside [SIZE_RANGE] and on a [SIZE_STEP]. */
    public val sizePercent: Int,
) {
    /** The camera values size as a factor: 1 at 100%. */
    public val scale: Float get() = sizePercent / 100f

    public fun isShown(tile: MonitorReadoutTile, photo: Boolean): Boolean =
        tile !in (if (photo) hiddenPhoto else hiddenVideo)

    public fun withShown(shown: Boolean, tile: MonitorReadoutTile, photo: Boolean): MonitorInterfaceLayout {
        fun Set<MonitorReadoutTile>.with() = if (shown) this - tile else this + tile
        return if (photo) of(hiddenVideo, hiddenPhoto.with(), sizePercent) else of(hiddenVideo.with(), hiddenPhoto, sizePercent)
    }

    public fun withSize(percent: Int): MonitorInterfaceLayout = of(hiddenVideo, hiddenPhoto, percent)

    public fun toJson(): JSONObject = JSONObject()
        .put("hiddenVideo", JSONArray(hiddenVideo.map { it.raw }.sorted()))
        .put("hiddenPhoto", JSONArray(hiddenPhoto.map { it.raw }.sorted()))
        .put("sizePercent", sizePercent)

    override fun equals(other: Any?): Boolean = other is MonitorInterfaceLayout && hiddenVideo == other.hiddenVideo &&
        hiddenPhoto == other.hiddenPhoto && sizePercent == other.sizePercent
    override fun hashCode(): Int = (hiddenVideo.hashCode() * 31 + hiddenPhoto.hashCode()) * 31 + sizePercent
    override fun toString(): String = "MonitorInterfaceLayout(hiddenVideo=$hiddenVideo, hiddenPhoto=$hiddenPhoto, sizePercent=$sizePercent)"

    public companion object {
        public val SIZE_RANGE: IntRange = 70..160
        public const val SIZE_STEP: Int = 5
        public const val DEFAULT_SIZE: Int = 100
        public val DEFAULT: MonitorInterfaceLayout = of()

        public fun of(hiddenVideo: Set<MonitorReadoutTile> = emptySet(), hiddenPhoto: Set<MonitorReadoutTile> = emptySet(),
            sizePercent: Int = DEFAULT_SIZE): MonitorInterfaceLayout =
            MonitorInterfaceLayout(hiddenVideo, hiddenPhoto, steppedSize(sizePercent))

        /** [percent] clamped to [SIZE_RANGE] and rounded to the nearest [SIZE_STEP]. */
        public fun steppedSize(percent: Int): Int {
            val clamped = percent.coerceIn(SIZE_RANGE)
            val steps = ((clamped - SIZE_RANGE.first).toDouble() / SIZE_STEP).roundToInt()
            return SIZE_RANGE.first + steps * SIZE_STEP
        }

        /** Missing keys take their defaults, and a tile this build does not know is dropped. */
        public fun fromJson(json: JSONObject): MonitorInterfaceLayout {
            fun tiles(key: String): Set<MonitorReadoutTile> = json.optJSONArray(key)?.let { list ->
                (0 until list.length()).mapNotNull { MonitorReadoutTile.fromRaw(list.optString(it)) }.toSet()
            } ?: emptySet()
            return of(tiles("hiddenVideo"), tiles("hiddenPhoto"), json.optInt("sizePercent", DEFAULT_SIZE))
        }
    }
}

/** The interface layout under an app key, as JSON. Unreadable storage reads as the default. */
public class MonitorInterfaceLayoutStore(private val storage: SharedPreferences, private val key: String) {
    init { require(key.isNotEmpty()) }

    public fun load(): MonitorInterfaceLayout = storage.getString(key, null)
        ?.let { raw -> runCatching { MonitorInterfaceLayout.fromJson(JSONObject(raw)) }.getOrNull() }
        ?: MonitorInterfaceLayout.DEFAULT

    public fun save(layout: MonitorInterfaceLayout) {
        storage.edit().putString(key, layout.toJson().toString()).apply()
    }
}

/** Settings copy for the readouts and layout card. Swift twin: `MonitorInterfaceLayoutCopy`. */
public object MonitorInterfaceLayoutCopy {
    public const val TITLE: String = "Readouts and Layout"
    public const val SIZE: String = "Camera Values Size"
    public const val SIZE_HELP: String = "Scales the camera values along the bottom, 70 to 160%. The record button keeps its size."
    public const val SMALLER: String = "Smaller"
    public const val LARGER: String = "Larger"
    public const val VIDEO_TILES: String = "Video readouts"
    public const val PHOTO_TILES: String = "Photo readouts"
    public const val TILES_HELP: String = "Hidden readouts leave the capture strip; the camera keeps its settings."
    public const val RESET_POSITIONS: String = "Reset On-Screen Tool Positions"
    public const val RESET_POSITIONS_HELP: String =
        "Puts the scopes, meters and false color key back where they start, in both orientations."
    public const val POSITIONS_RESET: String = "Tool positions reset."
    public fun sizeLabel(percent: Int): String = "$percent%"
}

/**
 * The operator's readout tiles and camera values size over the store, for the tiles this app's sources
 * report in video and in photo. Swift twin: `MonitorInterfaceLayoutModel`.
 */
public class MonitorInterfaceLayoutModel(
    private val store: MonitorInterfaceLayoutStore,
    public val videoTiles: List<MonitorReadoutTile>,
    public val photoTiles: List<MonitorReadoutTile>,
) {
    public var layout: MonitorInterfaceLayout by mutableStateOf(store.load())
        private set

    public val sizePercent: Int get() = layout.sizePercent
    public val scale: Float get() = layout.scale
    public val canShrink: Boolean get() = sizePercent > MonitorInterfaceLayout.SIZE_RANGE.first
    public val canGrow: Boolean get() = sizePercent < MonitorInterfaceLayout.SIZE_RANGE.last

    /** One [MonitorInterfaceLayout.SIZE_STEP] larger (positive [steps]) or smaller. */
    public fun stepSize(steps: Int): Unit = update(layout.withSize(sizePercent + steps * MonitorInterfaceLayout.SIZE_STEP))

    public fun isShown(tile: MonitorReadoutTile, photo: Boolean): Boolean = layout.isShown(tile, photo)

    public fun toggle(tile: MonitorReadoutTile, photo: Boolean): Unit =
        update(layout.withShown(!layout.isShown(tile, photo), tile, photo))

    /** [items] without the hidden tiles. An item with no tile always shows. */
    public fun <T> shown(items: List<T>, photo: Boolean, tile: (T) -> MonitorReadoutTile?): List<T> =
        items.filter { item -> tile(item)?.let { layout.isShown(it, photo) } ?: true }

    /** Puts a saved layout back (a monitor preset). */
    public fun restore(saved: MonitorInterfaceLayout): Unit = update(saved)

    /** The layout as a monitor preset part. */
    public val setupPart: MonitorSetupPart
        get() = MonitorSetupPart(MonitorSetupPartKeys.INTERFACE, capture = { layout.toJson().toString() },
            apply = { text -> runCatching { MonitorInterfaceLayout.fromJson(JSONObject(text)) }.getOrNull()?.let(::restore) })

    private fun update(next: MonitorInterfaceLayout) {
        if (next == layout) return
        layout = next
        store.save(next)
    }
}
