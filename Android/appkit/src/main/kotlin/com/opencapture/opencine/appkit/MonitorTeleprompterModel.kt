package com.opencapture.opencine.appkit

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.Properties
import androidx.compose.ui.geometry.Rect
import com.opencapture.monitorui.MonitorTeleprompterCopy
import com.opencapture.monitorui.TeleprompterScriptImportException
import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.opencapture.monitorui.TeleprompterScript
import com.opencapture.monitorui.TeleprompterScriptImport
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

/** One retained script and reading position, independent of any camera or picture owner. */
public class MonitorTeleprompterModel(
    private val preferences: SharedPreferences,
    private val keyPrefix: String,
    private val scriptFile: File,
    legacyPreferences: SharedPreferences? = null,
    private val loadLink: suspend (String) -> TeleprompterScript,
) {
    init {
        if (legacyPreferences != null) migrate(legacyPreferences)
    }

    /** Visible Go Live/status/notice bounds in root pixels, reported by the stream overlay. */
    public var streamControlsInRoot: Rect? by mutableStateOf(null)

    /** The saved offline copy. Import previews never replace it until Use script. */
    public var script: TeleprompterScript? by mutableStateOf(loadScript())
        private set
    /** Whether an accepted offline script is available. */
    public val hasScript: Boolean get() = script != null
    /** Saved script text size in logical platform points. */
    public var fontSize: Float by mutableStateOf(preferences.getFloat("${keyPrefix}fontSize", 40f).coerceIn(24f, 72f))
        private set
    /** Saved scrolling speed in logical points per second. */
    public var speed: Float by mutableStateOf(preferences.getFloat("${keyPrefix}speed", 36f).coerceIn(10f, 300f))
        private set
    /** Mirrors the script text without flipping the camera picture. */
    public var mirrored: Boolean by mutableStateOf(preferences.getBoolean("${keyPrefix}mirrored", false))
        private set
    /** Opacity of the black reading plate; text remains fully opaque. */
    public var backgroundOpacity: Float by mutableStateOf(preferences.getFloat("${keyPrefix}backgroundOpacity", .4f).coerceIn(0f, 1f))
        private set
    /** Shows the retained live picture behind the reading plate. */
    public var showsPreview: Boolean by mutableStateOf(preferences.getBoolean("${keyPrefix}showsPreview", true))
        private set
    /** Playback is transient: hiding the reader pauses without losing its position. */
    public var playing: Boolean by mutableStateOf(false)
        private set
    /** Transient reading offset in logical points, retained across overlay coverage. */
    public var position: Double by mutableDoubleStateOf(0.0)
        private set
    /** A separate validated preview awaiting the operator's Use script action. */
    public var candidate: TeleprompterScript? by mutableStateOf(null)
        private set
    /** Whether a native import is still in progress. */
    public var busy: Boolean by mutableStateOf(false)
        private set
    /** The last import failure; the accepted script is unchanged. */
    public var error: String? by mutableStateOf(null)
        private set
    private var operation = 0L
    private var importJob: Job? = null
    private var candidateKeepsPosition = false

    /** Validates pasted or edited text into a separate preview. */
    public suspend fun previewText(text: String, edited: Boolean = false): Unit = preview(keepPosition = edited) {
        withContext(Dispatchers.Default) {
            val imported = TeleprompterScriptImport.paste(text)
            if (edited) imported.copy(name = script?.name ?: imported.name, sourceUrl = script?.sourceUrl) else imported
        }
    }

    /** Previews a cancellable native load without replacing the saved offline script. */
    public suspend fun load(load: suspend () -> TeleprompterScript): Unit = preview(load = load)

    /** Validates before the host chooses a network route; refresh uses the same cancellable operation. */
    public suspend fun previewLink(value: String): Unit = preview {
        loadLink(TeleprompterScriptImport.link(value))
    }

    /** Commits only the explicitly previewed script and starts it paused at the beginning. */
    public fun useCandidate(): Boolean {
        val next = candidate ?: return false
        try {
            writeScript(next)
        } catch (_: IOException) {
            error = MonitorTeleprompterCopy.saveFailed
            return false
        }
        script = next
        candidate = null
        if (candidateKeepsPosition) pause() else reset()
        candidateKeepsPosition = false
        return true
    }

    /** Cancels in-flight import and retires its callbacks, leaving the current script intact. */
    public fun cancelImport(): Unit {
        operation++
        importJob?.cancel()
        importJob = null
        candidate = null
        candidateKeepsPosition = false
        busy = false
        error = null
    }

    /** Pauses reading without changing its offset. */
    public fun pause(): Unit { playing = false }
    /** Explicitly starts or pauses an accepted script. */
    public fun togglePlayback(): Unit { if (hasScript) playing = !playing }
    /** Pauses and returns the reader to its beginning. */
    public fun reset(): Unit { pause(); position = 0.0 }
    /** Stores a finite, nonnegative reading position. */
    public fun seek(value: Double): Unit { if (value.isFinite()) position = value.coerceAtLeast(0.0) }
    /** Saves text size and pauses before the reader relays out. */
    public fun updateFontSize(value: Float): Unit { pause(); fontSize = value.coerceIn(24f, 72f); saveOptions() }
    /** Saves the operator's scrolling speed. */
    public fun updateSpeed(value: Float): Unit { speed = value.coerceIn(10f, 300f); saveOptions() }
    /** Saves the text-only mirror setting. */
    public fun updateMirrored(value: Boolean): Unit { mirrored = value; saveOptions() }
    /** Saves the reading plate opacity. */
    public fun updateBackgroundOpacity(value: Float): Unit { backgroundOpacity = value.coerceIn(0f, 1f); saveOptions() }
    /** Saves live-picture versus text-only presentation. */
    public fun updateShowsPreview(value: Boolean): Unit { showsPreview = value; saveOptions() }

    private suspend fun preview(keepPosition: Boolean = false, load: suspend () -> TeleprompterScript) {
        cancelImport()
        pause()
        val request = operation
        importJob = currentCoroutineContext()[Job]
        busy = true
        try {
            val next = load()
            currentCoroutineContext().ensureActive()
            if (request == operation) {
                candidate = next
                candidateKeepsPosition = keepPosition
            }
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (failure: Exception) {
            if (request == operation) error = (failure as? TeleprompterScriptImportException)?.failure?.description ?: MonitorTeleprompterCopy.loadFailed
        } finally {
            if (request == operation) { busy = false; importJob = null }
        }
    }

    private fun loadScript(): TeleprompterScript? {
        if (!scriptFile.isFile) return null
        return try {
            val record = Properties().apply { scriptFile.reader().use(::load) }
            val text = record.getProperty("script")?.takeIf { it.isNotBlank() } ?: return null
            TeleprompterScript(text, record.getProperty("name", MonitorTeleprompterCopy.script), record.getProperty("sourceUrl"))
        } catch (_: IOException) { null } catch (_: IllegalArgumentException) { null }
    }

    private fun writeScript(next: TeleprompterScript) {
        val directory = requireNotNull(scriptFile.absoluteFile.parentFile)
        Files.createDirectories(directory.toPath())
        val temporary = File.createTempFile("script-", ".tmp", directory)
        try {
            val record = Properties().apply {
                setProperty("script", next.text)
                setProperty("name", next.name)
                next.sourceUrl?.let { setProperty("sourceUrl", it) }
            }
            temporary.writer().use { record.store(it, null) }
            Files.move(temporary.toPath(), scriptFile.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally { temporary.delete() }
    }

    private fun migrate(legacy: SharedPreferences) {
        val previous = legacy.all
        if (previous.isEmpty()) return
        val text = previous["script"] as? String
        if (!text.isNullOrBlank() && !scriptFile.exists()) {
            try {
                writeScript(TeleprompterScript(text, previous["name"] as? String ?: MonitorTeleprompterCopy.script,
                    previous["sourceUrl"] as? String))
            } catch (_: IOException) { return }
        }
        val destination = preferences.edit()
        val retired = legacy.edit()
        for (key in listOf("speed", "fontSize", "mirrored", "backgroundOpacity", "showsPreview")) {
            val target = keyPrefix + key
            if (!preferences.contains(target)) {
                when (val value = previous[key]) {
                    is Boolean -> destination.putBoolean(target, value)
                    is Float -> destination.putFloat(target, value)
                }
            }
            retired.remove(key)
        }
        if (destination.commit()) retired.remove("script").remove("name").remove("sourceUrl").apply()
    }

    private fun saveOptions() {
        preferences.edit().putFloat("${keyPrefix}fontSize", fontSize).putFloat("${keyPrefix}speed", speed).putBoolean("${keyPrefix}mirrored", mirrored)
            .putFloat("${keyPrefix}backgroundOpacity", backgroundOpacity).putBoolean("${keyPrefix}showsPreview", showsPreview).apply()
    }
}
