package com.opencapture.opencine.appkit

import com.opencapture.opencine.core.CameraCommand
import com.opencapture.opencine.core.CameraCommandIntent
import com.opencapture.opencine.core.CameraSessionID
import com.opencapture.opencine.core.CameraSnapshot
import com.opencapture.opencine.core.CaptureMode
import com.opencapture.opencine.core.CommandDispatchAdmission
import com.opencapture.opencine.core.CommandPreconditions
import com.opencapture.opencine.core.CommandStage
import com.opencapture.opencine.core.ConnectionState
import com.opencapture.opencine.core.ControlAuthority
import com.opencapture.opencine.core.ControlEpoch
import com.opencapture.opencine.core.MonotonicInstant
import com.opencapture.opencine.core.ObservationOrigin
import com.opencapture.opencine.core.ObservationValidity
import com.opencapture.opencine.core.RecordingState
import com.opencapture.opencine.core.rejection

public sealed interface VoiceCommand {
    public data object Start : VoiceCommand
    public data object Stop : VoiceCommand
    public data class Preset(val number: Int) : VoiceCommand
    public data object NextPreset : VoiceCommand
    public data object PreviousPreset : VoiceCommand

    public val changesSettings: Boolean get() = this != Start && this != Stop

    /** What the operator says for this command, in English in every interface language. */
    public val spoken: String get() = when (this) {
        Start -> "Camera, start"
        Stop -> "Camera, stop"
        is Preset -> "Camera, load $number"
        NextPreset -> "Camera, load next"
        PreviousPreset -> "Camera, load previous"
    }

    public fun allows(snapshot: CameraSnapshot): Boolean {
        val target = VoiceControlTarget.from(snapshot) ?: return false
        val required = if (this == Stop) RecordingState.RECORDING else RecordingState.IDLE
        if (target.recording != required) return false
        val intent = when (this) {
            Start -> CameraCommandIntent.StartRecording
            Stop -> CameraCommandIntent.StopRecording
            is Preset, NextPreset, PreviousPreset -> return true
        }
        return snapshot.rejection(CameraCommand(intent, CommandPreconditions(snapshot)), MonotonicInstant.now()) == null
    }

    public companion object {
        private val phrases by lazy { mapOf(
            "start" to Start, "record" to Start, "stop" to Stop,
            "load next" to NextPreset, "load previous" to PreviousPreset,
        ) }
        private val spokenPresetNumbers = mapOf("one" to 1, "two" to 2, "three" to 3, "four" to 4, "five" to 5,
            "six" to 6, "seven" to 7, "eight" to 8, "nine" to 9)
        private val separators = Regex("[\\s,.!?-]+")
        private val presetSeparators = Regex("[\\s,.!?]+")

        internal fun words(utterance: String): List<String> =
            utterance.lowercase().split(separators).filter(String::isNotEmpty)

        /** The beginning of a command: the rest may follow after a short pause. */
        internal fun isUnfinished(utterance: String): Boolean =
            words(utterance) in listOf(listOf("camera"), listOf("camera", "load"), listOf("camera", "preset"))

        public fun parse(utterance: String): VoiceCommand? {
            val text = utterance.lowercase()
            val words = words(text)
            if (words.firstOrNull() != "camera") return null
            phrases[words.drop(1).joinToString(" ")]?.let { return it }
            // Keep hyphens in preset phrases so a negative number cannot become a positive one.
            val preset = text.split(presetSeparators).filter(String::isNotEmpty)
            if (preset.size != 3 || preset[0] != "camera" || (preset[1] != "load" && preset[1] != "preset")) return null
            val name = preset[2]
            val number = spokenPresetNumbers[name] ?: name.toIntOrNull()?.takeIf { it > 0 && it.toString() == name }
            return number?.let(::Preset)
        }
    }
}

public data class VoiceControlTarget(
    val session: CameraSessionID, val epoch: ControlEpoch, val mode: CaptureMode, val recording: RecordingState?,
) {
    public companion object {
        public fun from(snapshot: CameraSnapshot?): VoiceControlTarget? {
            if (snapshot == null || snapshot.connection != ConnectionState.Ready ||
                snapshot.authority != ControlAuthority.Owner || snapshot.mode.validity != ObservationValidity.Valid
            ) return null
            val mode = snapshot.mode.value?.takeIf { it.role == CaptureMode.Role.VIDEO } ?: return null
            val recording = snapshot.recording.takeIf {
                it.origin == ObservationOrigin.CAMERA_REPORTED && it.validity == ObservationValidity.Valid
            }?.value
            return VoiceControlTarget(snapshot.session, snapshot.epoch, mode, recording)
        }
    }
}

/** Shared card, spoken state and feedback. Swift twin: MonitorVoiceCopy. */
public object MonitorVoiceCopy {
    public const val TITLE: String = "Voice control"
    public const val INTRO: String = "Tap Voice to listen for these commands."
    public const val START_TITLE: String = "Start recording"
    public const val START_HELP: String = "“Camera, start” or “Camera, record”"
    public const val STOP_TITLE: String = "Stop recording"
    public const val STOP_HELP: String = "“Camera, stop”"
    public const val PRESET_TITLE: String = "Recall preset"
    public const val PRESET_HELP: String =
        "“Camera, load next” or “Camera, load previous” follows the preset list. “Camera, load three” loads Preset 3."
    public const val OFF: String = "Off"
    public const val PREPARING: String = "Preparing"
    public const val LISTENING: String = "Listening"
    public const val PREPARING_NOTE: String = "Preparing voice control…"
    public const val LISTENING_NOTE: String = "Listening for Camera commands"
    public const val ENDED: String = "Voice listening ended. Tap Voice to resume."
    public const val PERMISSION: String = "Allow microphone access in Settings to use voice control."
    public const val MIC_UNAVAILABLE: String = "Couldn’t start the microphone. Check your audio input and try again."
    public const val RECOGNIZER_FAILURE: String = "The speech recognizer stopped. Tap Voice to try again."
    public const val MIC_BUSY: String = "The microphone is busy."
    public const val MODEL_MISSING: String = "Install English offline speech in Android settings."
    public const val UNAVAILABLE: String = "Offline speech recognition is unavailable."
    public const val DISABLED: String = "This voice command is disabled or unavailable."
    internal const val COMMAND_UNAVAILABLE: String = "Command unavailable in the current camera state."
    internal const val RECORDING_STARTED: String = "Recording started."
    internal const val RECORDING_STOPPED: String = "Recording stopped."
    internal const val NOT_SENT: String = "The recording command was not sent."
    internal const val NOT_CONFIRMED: String = "The recording command was not confirmed."
    internal const val LAST_PRESET: String = "Already at the last preset."
    internal const val FIRST_PRESET: String = "Already at the first preset."
    internal const val RECALL_UNAVAILABLE: String = "Preset recall is unavailable."
    internal fun say(command: String): String = "Say “$command”"
    internal fun presetUnavailable(name: String): String = "$name is unavailable."
}

/** An operator's voice toggle and feedback for the current live monitor. */
public class MonitorVoiceTool(
    public val state: State,
    public val canToggle: Boolean,
    /** While listening there is always something to read: what is heard, else what to say. */
    public val note: MonitorVoiceNote?,
    public val toggle: () -> Unit,
    public val pauseForSettings: () -> Unit,
    public val disarm: () -> Unit,
) {
    public enum class State(public val value: String) {
        OFF(MonitorVoiceCopy.OFF), PREPARING(MonitorVoiceCopy.PREPARING), LISTENING(MonitorVoiceCopy.LISTENING)
    }

    public val armed: Boolean get() = state != State.OFF
}

public suspend fun MonitorControlModel.executeVoiceCommand(
    command: VoiceCommand,
    target: VoiceControlTarget,
    presets: CameraSettingsPresetsModel,
    admission: CommandDispatchAdmission,
): String {
    val fresh = state.value.session?.snapshots?.value
    if (state.value.recordPending || fresh == null || VoiceControlTarget.from(fresh) != target || !command.allows(fresh)) {
        return MonitorVoiceCopy.COMMAND_UNAVAILABLE
    }
    return when (command) {
        VoiceCommand.Start, VoiceCommand.Stop -> {
            val stop = command == VoiceCommand.Stop
            val editor = recordEditor()?.takeIf { it.recording == stop }
            val receipt = editor?.let { commitRecordAndWait(it, admission) }
            when (receipt?.stage) {
                null -> MonitorVoiceCopy.NOT_SENT
                CommandStage.Confirmed -> if (stop) MonitorVoiceCopy.RECORDING_STOPPED else MonitorVoiceCopy.RECORDING_STARTED
                else -> MonitorControlModel.note(receipt.stage, if (stop) "Stop" else "Record")
                    ?: MonitorVoiceCopy.NOT_CONFIRMED
            }
        }
        is VoiceCommand.Preset -> {
            val name = "Preset ${command.number}"
            val preset = presets.presets.firstOrNull { it.name.equals(name, ignoreCase = true) }
            preset?.let { presets.recall(it, admission) }?.let(CameraSettingsPresetCopy::result)
                ?: MonitorVoiceCopy.presetUnavailable(name)
        }
        VoiceCommand.NextPreset, VoiceCommand.PreviousPreset ->
            presets.recallAdjacent(next = command == VoiceCommand.NextPreset, admission = admission)
    }
}
