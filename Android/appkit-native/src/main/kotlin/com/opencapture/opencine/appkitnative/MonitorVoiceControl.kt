package com.opencapture.opencine.appkitnative

import android.Manifest
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.opencapture.opencine.appkit.MonitorVoiceCopy
import com.opencapture.opencine.appkit.MonitorVoiceNote
import com.opencapture.opencine.appkit.MonitorVoicePreferences
import com.opencapture.opencine.appkit.MonitorVoiceTool
import com.opencapture.opencine.appkit.VoiceCommand
import com.opencapture.opencine.appkit.VoiceControlTarget
import com.opencapture.opencine.appkit.VoiceUtteranceGate
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.ceil
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** The current foreground, on-device listening session. [VoiceUtteranceGate] decides what acts. */
private class VoiceRecognition(private val context: Context, private val scope: CoroutineScope) {
    private var service: SpeechRecognizer? = null
    private var audio: MonitorVoiceAudio? = null
    private var alive: AtomicBoolean? = null
    private var action: Job? = null
    private var due: Job? = null
    var state by mutableStateOf(MonitorVoiceTool.State.OFF)
        private set
    val armed get() = state != MonitorVoiceTool.State.OFF
    var note by mutableStateOf<MonitorVoiceNote?>(null)
        private set

    private fun say(text: String) { note = MonitorVoiceNote(MonitorVoiceNote.Kind.MESSAGE, text) }

    fun start(
        canListen: () -> Boolean,
        accepts: (VoiceCommand) -> Boolean,
        run: suspend (VoiceCommand, () -> Boolean) -> String,
    ) {
        if (armed || Build.VERSION.SDK_INT < 31 || !canListen()) return
        val recognizer = runCatching { SpeechRecognizer.createOnDeviceSpeechRecognizer(context) }
            .getOrElse { say(MonitorVoiceCopy.UNAVAILABLE); return }
        val current = AtomicBoolean(true)
        service = recognizer
        alive = current
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, "en-US")
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            runCatching {
                val input = MonitorVoiceAudio()
                audio = input
                input.configure(intent)
                input.start {
                    scope.launch {
                        if (current.get()) stop(MonitorVoiceCopy.MIC_UNAVAILABLE)
                    }
                }
            }.onFailure {
                stop(MonitorVoiceCopy.MIC_UNAVAILABLE)
                return
            }
        }
        state = MonitorVoiceTool.State.PREPARING
        note = MonitorVoiceNote(MonitorVoiceNote.Kind.HINT, MonitorVoiceCopy.PREPARING_NOTE)
        // The recognizer names no audio times: results count from the last final one to their arrival.
        // It has no way to close a phrase early either, but sends interim results several times a second.
        val gate = VoiceUtteranceGate()
        var speechBegan = false
        var lastFinal = seconds()
        var running: VoiceCommand? = null
        var ended = false

        fun listening() {
            if (current.get() && state == MonitorVoiceTool.State.PREPARING) {
                state = MonitorVoiceTool.State.LISTENING
                note = null
            }
        }

        /** The recognizer ended. A command that already runs still gets its answer. */
        fun end(note: String) {
            if (!current.get()) return
            ended = true
            due?.cancel()
            if (running == null) stop(note)
        }

        /** Runs what the gate releases now, or looks again when a waiting command is due. */
        fun act() {
            due?.cancel()
            if (!current.get() || !canListen()) return
            val now = seconds()
            val heard = gate.take(now, running, accepts)
            if (heard == null) {
                due = gate.dueAt?.let { at ->
                    scope.launch {
                        delay(ceil((at - now) * 1_000).toLong())
                        act()
                    }
                }
                return
            }
            if (!heard.allowed) return say(MonitorVoiceCopy.DISABLED)
            running = heard.command
            note = MonitorVoiceNote(MonitorVoiceNote.Kind.ACCEPTED, heard.command.spoken)
            action = scope.launch {
                val result = run(heard.command) { current.get() && accepts(heard.command) }
                if (!current.get()) return@launch
                running = null
                if (ended) return@launch stop(result)
                say(result)
                act()
            }
        }

        fun hear(results: Bundle?, isFinal: Boolean) {
            if (!current.get() || ended) return
            if (!canListen()) {
                stop()
                return
            }
            listening()
            val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
            val now = seconds()
            gate.hear(text, start = lastFinal, end = now, isFinal, speechEnded = isFinal, now)
            if (isFinal) lastFinal = now
            // Live words never cover a command that was taken or the camera's answer to it.
            if (note?.kind != MonitorVoiceNote.Kind.ACCEPTED && note?.kind != MonitorVoiceNote.Kind.MESSAGE) {
                gate.phrase?.let { note = MonitorVoiceNote.heard(it) }
            }
            act()
        }

        try {
            recognizer.setRecognitionListener(object : RecognitionListener {
                override fun onSegmentResults(segmentResults: Bundle) = hear(segmentResults, isFinal = true)
                override fun onResults(results: Bundle?) {
                    if (speechBegan) hear(results, isFinal = true)
                    end(MonitorVoiceCopy.ENDED)
                }
                override fun onEndOfSegmentedSession() = end(MonitorVoiceCopy.ENDED)

                override fun onError(error: Int) {
                    val note = when (error) {
                        SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT ->
                            MonitorVoiceCopy.ENDED
                        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> MonitorVoiceCopy.MIC_BUSY
                        SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> MonitorVoiceCopy.MODEL_MISSING
                        else -> MonitorVoiceCopy.RECOGNIZER_FAILURE
                    }
                    end(note)
                }

                override fun onReadyForSpeech(params: Bundle?) = listening()
                override fun onBeginningOfSpeech() { listening(); speechBegan = true }
                override fun onEndOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onPartialResults(partialResults: Bundle?) = hear(partialResults, isFinal = false)
                override fun onEvent(eventType: Int, params: Bundle?) {}
            })
            recognizer.startListening(intent)
        } catch (_: RuntimeException) {
            stop(MonitorVoiceCopy.UNAVAILABLE)
        }
    }

    fun stop(message: String? = null) {
        alive?.set(false)
        alive = null
        due?.cancel()
        due = null
        action?.cancel()
        action = null
        audio?.close()
        audio = null
        service?.cancel()
        service?.destroy()
        service = null
        state = MonitorVoiceTool.State.OFF
        note = null
        message?.let(::say)
    }

    fun permissionDenied() = say(MonitorVoiceCopy.PERMISSION)

    fun clear(shown: MonitorVoiceNote) { if (note == shown) note = null }

    private fun seconds(): Double = SystemClock.elapsedRealtime() / 1_000.0
}

/** The monitor and Settings offer Voice only on devices with on-device speech recognition. */
public fun monitorVoiceSupported(context: Context): Boolean =
    Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && SpeechRecognizer.isOnDeviceRecognitionAvailable(context)

@Composable
public fun rememberMonitorVoiceTool(
    target: VoiceControlTarget?,
    stream: LiveStreamCoordinator?,
    preferences: MonitorVoicePreferences,
    settingsOpen: Boolean,
    canListen: () -> Boolean,
    execute: suspend (VoiceCommand, () -> Boolean, VoiceControlTarget) -> String,
): MonitorVoiceTool? {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val available = remember(context) { monitorVoiceSupported(context) }
    if (!available) return null
    val recognition = remember(context, scope) { VoiceRecognition(context, scope) }
    val run by rememberUpdatedState(execute)
    val availableInMonitor by rememberUpdatedState(canListen)
    val voicePreferences by rememberUpdatedState(preferences)
    val selectedTarget by rememberUpdatedState(target)
    var permissionTarget by remember { mutableStateOf<VoiceControlTarget?>(null) }
    var settingsResumeTarget by remember { mutableStateOf<VoiceControlTarget?>(null) }
    fun sameSource(expected: VoiceControlTarget): Boolean = selectedTarget?.let {
        it.session == expected.session && it.epoch == expected.epoch && it.mode == expected.mode
    } == true
    fun arm(expected: VoiceControlTarget) {
        recognition.start(
            canListen = {
                voicePreferences.canArm && sameSource(expected) && availableInMonitor() &&
                    context.getSystemService(KeyguardManager::class.java)?.isDeviceLocked != true
            },
            accepts = { voicePreferences.allows(it) },
        ) { command, current -> run(command, current, expected) }
    }
    val pauseForSettings = {
        if (recognition.armed) settingsResumeTarget = selectedTarget
        permissionTarget = null
        recognition.stop()
    }
    fun disarm() {
        settingsResumeTarget = null
        recognition.stop()
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val expected = permissionTarget
        permissionTarget = null
        if (granted && lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) {
            expected?.let { arm(it) }
        } else if (!granted) {
            recognition.permissionDenied()
        }
    }
    LaunchedEffect(target?.session, target?.epoch, target?.mode) {
        settingsResumeTarget = settingsResumeTarget?.takeIf(::sameSource)
        recognition.stop()
    }
    LaunchedEffect(settingsOpen) {
        if (settingsOpen) {
            pauseForSettings()
        } else {
            val expected = settingsResumeTarget
            settingsResumeTarget = null
            expected?.let { arm(it) }
        }
    }
    LaunchedEffect(recognition.note) {
        val note = recognition.note ?: return@LaunchedEffect
        delay(note.kind.holdMillis ?: return@LaunchedEffect)
        recognition.clear(note)
    }
    DisposableEffect(lifecycle, stream) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE) disarm()
        }
        val screenLock = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                permissionTarget = null
                disarm()
            }
        }
        ContextCompat.registerReceiver(context, screenLock, IntentFilter(Intent.ACTION_SCREEN_OFF),
            ContextCompat.RECEIVER_NOT_EXPORTED)
        lifecycle.addObserver(observer)
        stream?.beforeMicrophoneCapture = {
            permissionTarget = null
            disarm()
        }
        onDispose {
            lifecycle.removeObserver(observer)
            context.unregisterReceiver(screenLock)
            stream?.beforeMicrophoneCapture = null
            disarm()
        }
    }
    if (target == null || settingsOpen) return null
    val note = recognition.note ?: MonitorVoiceNote.hint(target.recording, preferences::allows)
        .takeIf { recognition.state == MonitorVoiceTool.State.LISTENING }
    return MonitorVoiceTool(recognition.state, recognition.armed || preferences.canArm, note, toggle = {
        if (recognition.armed) disarm()
        else if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO)
            == PackageManager.PERMISSION_GRANTED
        ) arm(target)
        else {
            permissionTarget = target
            permission.launch(Manifest.permission.RECORD_AUDIO)
        }
    }, pauseForSettings = pauseForSettings, disarm = ::disarm)
}
