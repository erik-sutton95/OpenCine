package com.opencapture.opencine.appkit

import com.opencapture.opencine.core.RecordingState

/** What the monitor's Voice capsule says while the microphone is on. Swift twin: `MonitorVoiceNote`. */
public data class MonitorVoiceNote(val kind: Kind, val text: String) {
    public enum class Kind(
        /** How long the note stays; null until another replaces it. */
        public val holdMillis: Long?,
    ) {
        /** What to say now, or that listening is about to start. */
        HINT(null),
        /** The words as they are heard. */
        HEARD(1_500),
        /** A command was taken; the camera has not answered yet. */
        ACCEPTED(null),
        /** The camera's answer, or why Voice cannot act. */
        MESSAGE(2_000),
    }

    public companion object {
        /** The last words heard, in quotes. */
        public fun heard(phrase: String): MonitorVoiceNote {
            val words = phrase.split(Regex("\\s+")).filter(String::isNotEmpty)
            return MonitorVoiceNote(Kind.HEARD,
                "“${if (words.size > 5) "…" else ""}${words.takeLast(5).joinToString(" ")}”")
        }

        /** The command that fits the camera's state and is on in Settings. */
        public fun hint(recording: RecordingState?, allows: (VoiceCommand) -> Boolean): MonitorVoiceNote {
            val fitting = when (recording) {
                RecordingState.IDLE -> listOf(VoiceCommand.Start, VoiceCommand.NextPreset)
                RecordingState.RECORDING -> listOf(VoiceCommand.Stop)
                else -> emptyList()
            }
            return MonitorVoiceNote(Kind.HINT, fitting.firstOrNull(allows)?.let { MonitorVoiceCopy.say(it.spoken) }
                ?: MonitorVoiceCopy.LISTENING_NOTE)
        }
    }
}
