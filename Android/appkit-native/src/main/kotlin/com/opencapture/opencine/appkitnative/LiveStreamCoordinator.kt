package com.opencapture.opencine.appkitnative

import com.opencapture.monitorui.LiveStreamActions
import com.opencapture.monitorui.LiveStreamCopy
import com.opencapture.monitorui.LiveStreamEligibility
import com.opencapture.monitorui.LiveStreamEnd
import com.opencapture.monitorui.LiveStreamHealth
import com.opencapture.monitorui.LiveStreamKeyState
import com.opencapture.monitorui.LiveStreamPhase
import com.opencapture.monitorui.LiveStreamQuality
import com.opencapture.monitorui.LiveStreamQualityKind
import com.opencapture.monitorui.LiveStreamQualityOption
import com.opencapture.monitorui.LiveStreamServiceOption
import com.opencapture.monitorui.LiveStreamState
import com.opencapture.monitorui.LiveStreamStatusState
import com.opencapture.monitorui.LiveStreamWarning
import com.opencapture.monitorui.isRunning
import com.opencapture.opencine.streaming.StreamCatalog
import com.opencapture.opencine.streaming.StreamConnectionRoute
import com.opencapture.opencine.streaming.StreamDestinationCheck
import com.opencapture.opencine.streaming.StreamDestinationProblem
import com.opencapture.opencine.streaming.StreamDeviceWarning
import com.opencapture.opencine.streaming.StreamEnd
import com.opencapture.opencine.streaming.StreamHealth
import com.opencapture.opencine.streaming.StreamKeyStore
import com.opencapture.opencine.streaming.StreamOutputFormat
import com.opencapture.opencine.streaming.StreamPhase
import com.opencapture.opencine.streaming.StreamPublisher
import com.opencapture.opencine.streaming.StreamQualityChoice
import com.opencapture.opencine.streaming.StreamServicePreset
import com.opencapture.opencine.streaming.StreamStatus
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/** The selected camera's real picture, as the app knows it; a null rate means unstated. */
data class LiveStreamSource(val width: Int, val height: Int, val fpsNum: Int?, val fpsDen: Int?)

/** What one stream needs from the composition, handed to the publisher factory. */
class LiveStreamRequest(
    val format: StreamOutputFormat,
    val presetId: String,
    /** The saved server for a preset that asks for one; empty otherwise. */
    val enteredServerUrl: String,
    val streamKey: String,
    /** Center crop to fill (the vertical preset) instead of fitting with bars. */
    val crop: Boolean,
) {
    override fun toString(): String = "LiveStreamRequest(${format.width}x${format.height})"
}

/** The operator's non-secret live stream choices; production is app-private preferences. */
interface LiveStreamSettings {
    var selectedServiceId: String?
    var showOnMonitor: Boolean

    /** The remembered Quality choice ([StreamQualityChoice.wireName]); null for the default. */
    var selectedQualityId: String?
        get() = null
        set(_) {}
}

/** The microphone while live. [start] throws when it cannot capture (permission denied). */
interface LiveStreamMicrophone {
    fun start(onPcm: (ShortArray, Int) -> Unit)

    fun stop()
}

/** Heat and battery while live; never stops a stream. */
interface LiveStreamDeviceWatch {
    fun start(onChange: (Set<StreamDeviceWarning>) -> Unit)

    fun stop()
}

/**
 * One app's live streaming: the settings card's values, the Go live control and the stream
 * itself (Android twin of the iOS composition). App differences arrive through [route] and
 * [source]; the coordinator never sends a camera command, and a stream failure never reaches the
 * monitor or camera control.
 *
 * Foreground only: [onBackground] ends a running stream and the notice offers a restart.
 * The screen stays awake while a stream runs (`LiveStreamHostEffects`). Heat and low battery warn
 * and never stop the stream.
 */
class LiveStreamCoordinator(
    private val catalog: StreamCatalog,
    private val keys: StreamKeyStore,
    private val settings: LiveStreamSettings,
    private val route: () -> StreamConnectionRoute?,
    private val source: () -> LiveStreamSource?,
    private val publisherFactory: (LiveStreamRequest) -> StreamPublisher,
    private val microphone: () -> LiveStreamMicrophone?,
    private val deviceWatch: () -> LiveStreamDeviceWatch?,
    private val clock: () -> Long,
    private val scope: CoroutineScope,
    /** The app's preferences file where the microphone ask remembers a refusal. */
    val permissionPreferences: String = "opencine.live-stream.permissions",
) : LiveStreamActions {
    private val presets: List<StreamServicePreset> = catalog.presets()
    internal var beforeMicrophoneCapture: (() -> Unit)? = null
    private val mutableState = MutableStateFlow(LiveStreamState())
    val state: StateFlow<LiveStreamState> = mutableState.asStateFlow()

    private val monitorControls = MutableStateFlow(0)

    /**
     * The root Live pill is due: a stream runs and no monitor shows its Go live control (the
     * monitor closed, another stage covers it).
     */
    val showsRootPill: StateFlow<Boolean> = combine(mutableState, monitorControls) { state, controls ->
        state.phase.isRunning && controls == 0
    }.stateIn(scope, SharingStarted.Eagerly, false)

    /** A monitor overlay with the Go live control came on screen; pair with [monitorControlsGone]. */
    fun monitorControlsAppeared() = monitorControls.update { it + 1 }

    /** A monitor overlay from [monitorControlsAppeared] left the screen. */
    fun monitorControlsGone() = monitorControls.update { (it - 1).coerceAtLeast(0) }

    private data class Intent(
        val preset: StreamServicePreset,
        val server: String,
        val key: StreamKeyStore.Lookup.Stored,
        val route: StreamConnectionRoute,
        val camera: LiveStreamSource?,
        val choice: StreamQualityChoice,
        val output: StreamOutputFormat,
    ) {
        fun request() = LiveStreamRequest(output, preset.id, server, key.value, crop = preset.portrait)
        override fun toString() = "StreamIntent(${preset.id})"
    }

    private sealed interface Session {
        data object Idle : Session
        class Authorizing(val intent: Intent) : Session
        class Interrupted(val intent: Intent) : Session
    }

    /** Acquire each resource before calling its fallible start. Roll back in reverse order. */
    private class Run(val intent: Intent, val publisher: StreamPublisher) : Session, AutoCloseable {
        var microphone: LiveStreamMicrophone? = null
        var watch: LiveStreamDeviceWatch? = null
        var observer: Job? = null
        var stopping: LiveStreamEnd? = null

        override fun close() {
            observer?.cancel()
            val _ = runCatching { watch?.stop() }
            val _ = runCatching { microphone?.stop() }
            publisher.stop()
        }
    }

    private var session: Session = Session.Idle
    private var rememberedQuality: StreamQualityChoice =
        StreamQualityChoice.fromWire(settings.selectedQualityId) ?: StreamQualityChoice.CAMERA_FEED

    init {
        val services = presets.map { it.option() }
        val selected = settings.selectedServiceId?.takeIf { id -> services.any { it.id == id } } ?: services.firstOrNull()?.id
        mutableState.value = LiveStreamState(services = services, selectedServiceId = selected,
            showOnMonitor = settings.showOnMonitor)
        refresh()
    }

    /** Re-reads the route, the source and the saved key; call when the camera link changes. */
    fun refresh() {
        val preset = selectedPreset()
        val camera = source()
        mutableState.update { state ->
            if (preset == null) return@update state
            val saved = keys.key(preset.id)
            val server = if (preset.requiresServerEntry) {
                (keys.server(preset.id) as? StreamKeyStore.Lookup.Stored)?.value ?: state.server.takeIf {
                    saved !is StreamKeyStore.Lookup.Stored
                }.orEmpty()
            } else {
                ""
            }
            state.copy(
                server = server,
                keyState = when (saved) {
                    StreamKeyStore.Lookup.Absent -> LiveStreamKeyState.ABSENT
                    is StreamKeyStore.Lookup.Stored -> LiveStreamKeyState.SAVED
                    StreamKeyStore.Lookup.Unavailable -> LiveStreamKeyState.UNAVAILABLE
                },
                quality = if (state.phase.isRunning) {
                    state.quality
                } else {
                    camera?.let { source ->
                        val choice = effectiveQuality(source)
                        format(preset, source, choice)?.quality(choice)
                    }
                },
                sourceHeight = camera?.height,
                eligibility = eligibility(),
                qualityOptions = offeredQualities(camera).map { it.option() },
                selectedQualityId = effectiveQuality(camera).wireName,
            )
        }
    }

    // MARK: Settings

    override fun selectService(id: String) {
        if (state.value.phase.isRunning || presets.none { it.id == id }) return
        if (state.value.selectedServiceId != id) settingsChanged()
        settings.selectedServiceId = id
        mutableState.update { it.copy(selectedServiceId = id, server = "", problem = null) }
        refresh()
    }

    override fun setServer(text: String) {
        if (state.value.phase.isRunning) return
        if (text != state.value.server) settingsChanged()
        mutableState.update { it.copy(server = text, problem = null) }
    }

    override fun saveKey(key: String) {
        val preset = selectedPreset() ?: return
        if (state.value.phase.isRunning || state.value.keyState == LiveStreamKeyState.UNAVAILABLE) return
        val server = if (preset.requiresServerEntry) state.value.server.trim() else ""
        when (val check = catalog.check(preset.id, server, key)) {
            is StreamDestinationCheck.Invalid -> mutableState.update {
                it.copy(problem = LiveStreamCopy.problem(check.problem.wireName(), custom = preset.allowsPlainRtmp))
            }
            is StreamDestinationCheck.Ok -> {
                settingsChanged()
                val saved = keys.save(key.trim(), server.takeIf { preset.requiresServerEntry }, preset.id)
                mutableState.update { it.copy(problem = null) }
                if (saved) refresh() else mutableState.update { it.copy(keyState = LiveStreamKeyState.UNAVAILABLE) }
            }
        }
    }

    override fun removeKey() {
        val preset = selectedPreset() ?: return
        if (state.value.phase.isRunning) return
        settingsChanged()
        keys.remove(preset.id)
        mutableState.update { it.copy(server = "") }
        refresh()
    }

    override fun selectQuality(id: String) {
        if (state.value.phase.isRunning) return
        val choice = StreamQualityChoice.fromWire(id) ?: return
        if (rememberedQuality != choice) settingsChanged()
        rememberedQuality = choice
        settings.selectedQualityId = choice.wireName
        refresh()
    }

    override fun setShowOnMonitor(show: Boolean) {
        settings.showOnMonitor = show
        mutableState.update { it.copy(showOnMonitor = show) }
    }

    // MARK: The stream

    private fun settingsChanged() {
        if (session is Session.Interrupted) dismissNotice()
    }

    private fun intent(): Intent? {
        val preset = selectedPreset() ?: return null
        val route = route()?.takeIf { catalog.canStream(it) } ?: return null
        val key = keys.key(preset.id) as? StreamKeyStore.Lookup.Stored ?: return null
        val server = if (preset.requiresServerEntry) {
            (keys.server(preset.id) as? StreamKeyStore.Lookup.Stored)?.value ?: return null
        } else {
            ""
        }
        val camera = source()
        val choice = effectiveQuality(camera)
        val output = format(preset, camera ?: LiveStreamSource(1280, 720, null, null), choice) ?: return null
        return Intent(preset, server, key, route, camera, choice, output)
    }

    /** The permission UI may resume or abandon only the start it displayed. */
    internal class Confirmation(val resume: () -> Unit, val cancel: () -> Unit)

    internal fun captureStart(): Confirmation? {
        if (state.value.phase.isRunning || !scope.isActive) return null
        refresh()
        return reserveStart(intent() ?: return null)
    }

    private fun reserveStart(confirmed: Intent): Confirmation {
        val request = Session.Authorizing(confirmed)
        session = request
        mutableState.update {
            it.copy(phase = LiveStreamPhase.Connecting, status = null, warnings = emptySet(),
                quality = request.intent.output.quality(request.intent.choice))
        }
        return Confirmation(
            resume = {
                if (session === request) {
                    if (scope.isActive && request.intent == intent()) begin(request)
                    else end(LiveStreamEnd.Stopped)
                }
            },
            cancel = { if (session === request) end(LiveStreamEnd.Stopped) },
        )
    }

    override fun goLive() {
        captureStart()?.let { it.resume() }
    }

    private fun begin(request: Session.Authorizing) {
        val run = try {
            Run(request.intent, publisherFactory(request.intent.request()))
        } catch (_: Exception) {
            if (session === request) end(LiveStreamEnd.Stopped)
            return
        }
        if (session !== request) return run.close()
        session = run
        try {
            run.microphone = microphone()
            run.microphone?.let { mic ->
                beforeMicrophoneCapture?.invoke()
                if (session !== run) return
                mic.start(run.publisher::submitAudio)
            }
        } catch (_: Exception) {
            if (session === run) end(LiveStreamEnd.MicrophoneDenied)
            return
        }
        if (session !== run) return
        try {
            run.watch = deviceWatch()
            run.watch?.start { warnings ->
                scope.launch {
                    if (session === run && run.stopping == null) mutableState.update { it.copy(warnings = warnings.ui()) }
                }
            }
            if (session !== run) return
            val result = run.publisher.start()
            if (session !== run) return
            if (result is StreamDestinationCheck.Invalid) return end(LiveStreamEnd.Unreachable)
        } catch (_: Exception) {
            if (session === run) end(LiveStreamEnd.Unreachable)
            return
        }

        // Register cancellation before the first status, including a synchronous startup failure.
        val observer = scope.launch(start = CoroutineStart.LAZY) {
            launch { run.publisher.status.collect { status -> onStatus(run, status) } }
            while (true) {
                delay(1_000)
                onStatus(run, run.publisher.status.value)
            }
        }
        run.observer = observer
        observer.invokeOnCompletion { if (session === run) end(LiveStreamEnd.Stopped) }
        observer.start()
    }

    override fun stop() = stop(LiveStreamEnd.Stopped)

    private fun stop(reason: LiveStreamEnd) {
        when (val current = session) {
            is Session.Authorizing -> end(LiveStreamEnd.Stopped)
            is Run -> {
                if (current.stopping != null) return
                current.stopping = reason
                // Before observation there is no asynchronous publisher completion to wait for.
                if (current.observer == null) end(reason) else current.publisher.stop()
            }
            else -> Unit
        }
    }

    override fun restart() {
        val previous = session as? Session.Interrupted ?: return
        if (!scope.isActive || previous.intent != intent()) return dismissNotice()
        reserveStart(previous.intent).resume()
    }

    override fun dismissNotice() {
        if (state.value.phase !is LiveStreamPhase.Ended) return
        session = Session.Idle
        mutableState.update { it.copy(phase = LiveStreamPhase.Idle) }
    }

    /** Leaving during permission cancels it. Only an acquired stream offers restart. */
    fun onBackground() = stop(LiveStreamEnd.Background)

    private fun onStatus(run: Run, status: StreamStatus) {
        if (session !== run) return
        val phase = when (val phase = status.phase) {
            is StreamPhase.Ended -> return end(when (val reason = phase.end) {
                StreamEnd.Stopped -> run.stopping ?: LiveStreamEnd.Stopped
                is StreamEnd.Refused -> LiveStreamEnd.Refused(reason.reason)
                StreamEnd.GaveUp -> if (status.liveSinceNs == null) LiveStreamEnd.Unreachable else LiveStreamEnd.GaveUp
            })
            StreamPhase.Connecting -> LiveStreamPhase.Connecting
            StreamPhase.Live -> LiveStreamPhase.Live
            is StreamPhase.Reconnecting -> LiveStreamPhase.Reconnecting(phase.attempt)
        }
        if (run.stopping != null) return
        mutableState.update {
            it.copy(phase = phase, status = LiveStreamStatusState(
                phase = phase,
                elapsedSeconds = status.liveSinceNs?.let { since -> ((clock() - since) / 1_000_000_000).toInt() } ?: 0,
                sentBitrateBps = status.sentBitrateBps,
                droppedGroups = status.droppedVideoGroups,
                health = when (status.health) {
                    StreamHealth.GOOD -> LiveStreamHealth.GOOD
                    StreamHealth.CONGESTED -> LiveStreamHealth.CONGESTED
                    StreamHealth.OFFLINE -> LiveStreamHealth.OFFLINE
                },
            ))
        }
    }

    private fun end(reason: LiveStreamEnd) {
        val run = session as? Run
        session = if (reason == LiveStreamEnd.Background && run != null) Session.Interrupted(run.intent) else Session.Idle
        run?.close()
        mutableState.update {
            it.copy(
                phase = if (reason == LiveStreamEnd.Stopped) LiveStreamPhase.Idle else LiveStreamPhase.Ended(reason),
                status = null, warnings = emptySet(),
            )
        }
        refresh()
    }

    private fun selectedPreset(): StreamServicePreset? =
        presets.firstOrNull { it.id == state.value.selectedServiceId } ?: presets.firstOrNull()

    private fun eligibility(): LiveStreamEligibility {
        val current = route() ?: return LiveStreamEligibility.NO_CAMERA
        return when {
            catalog.canStream(current) -> LiveStreamEligibility.ALLOWED
            current == StreamConnectionRoute.CAMERA_WIFI -> LiveStreamEligibility.CAMERA_WIFI
            else -> LiveStreamEligibility.NO_CAMERA
        }
    }

    private fun offeredQualities(camera: LiveStreamSource?): List<StreamQualityChoice> =
        StreamQualityChoice.offered(camera?.width, camera?.height)

    /** The running stream's choice; otherwise the remembered one while offered, else the camera feed. */
    private fun effectiveQuality(camera: LiveStreamSource?): StreamQualityChoice =
        (session as? Run)?.intent?.choice ?: rememberedQuality.takeIf { it in offeredQualities(camera) }
            ?: StreamQualityChoice.CAMERA_FEED

    private fun format(
        preset: StreamServicePreset,
        camera: LiveStreamSource,
        choice: StreamQualityChoice = effectiveQuality(camera),
    ): StreamOutputFormat? =
        catalog.format(preset.id, camera.width, camera.height, camera.fpsNum, camera.fpsDen, choice = choice)

    private fun StreamOutputFormat.quality(choice: StreamQualityChoice) =
        LiveStreamQuality(
            width, height, framesPerSecond, videoBitrateBps,
            when (choice) {
                StreamQualityChoice.CAMERA_FEED -> LiveStreamQualityKind.SOURCE
                StreamQualityChoice.UPSCALED_1080P -> LiveStreamQualityKind.UPSCALED
                StreamQualityChoice.CAMERA_1080P -> LiveStreamQualityKind.CAMERA
            },
        )

    private fun StreamQualityChoice.option() = when (this) {
        StreamQualityChoice.CAMERA_FEED -> LiveStreamQualityOption(wireName, LiveStreamCopy.QUALITY_CAMERA_FEED)
        StreamQualityChoice.UPSCALED_1080P ->
            LiveStreamQualityOption(wireName, LiveStreamCopy.QUALITY_UPSCALED, LiveStreamCopy.QUALITY_UPSCALED_DETAIL)
        // Never offered here until the Android relay's hardware pass.
        StreamQualityChoice.CAMERA_1080P ->
            LiveStreamQualityOption(wireName, LiveStreamCopy.QUALITY_CAMERA, LiveStreamCopy.QUALITY_CAMERA_DETAIL)
    }

    private fun StreamServicePreset.option() = LiveStreamServiceOption(
        id = id, name = displayName, keyHint = keyHint, needsServer = requiresServerEntry,
        acceptsPlainServer = allowsPlainRtmp, vertical = portrait,
    )

    private fun Set<StreamDeviceWarning>.ui(): Set<LiveStreamWarning> = mapNotNull {
        when (it) {
            StreamDeviceWarning.HOT, StreamDeviceWarning.CRITICAL_HEAT -> LiveStreamWarning.HOT
            StreamDeviceWarning.LOW_BATTERY -> LiveStreamWarning.LOW_BATTERY
        }
    }.toSet()

    private fun StreamDestinationProblem.wireName(): String = when (this) {
        StreamDestinationProblem.NOT_RTMPS -> "notRTMPS"
        StreamDestinationProblem.EMPTY_KEY -> "emptyKey"
        StreamDestinationProblem.KEY_LOOKS_LIKE_URL -> "keyLooksLikeURL"
        StreamDestinationProblem.INVALID_SERVER_URL, StreamDestinationProblem.INVALID_FORMAT,
        StreamDestinationProblem.UNKNOWN_PRESET -> "invalidServerURL"
    }
}
