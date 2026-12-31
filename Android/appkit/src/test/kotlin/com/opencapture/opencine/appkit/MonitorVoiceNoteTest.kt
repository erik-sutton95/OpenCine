package com.opencapture.opencine.appkit

import com.opencapture.opencine.core.RecordingState
import kotlin.test.Test
import kotlin.test.assertEquals

/** Swift twin: `MonitorVoiceHintTests`. */
class MonitorVoiceNoteTest {
    @Test fun theHintNamesTheCommandThatWorksNow() {
        fun hint(recording: RecordingState?, vararg off: VoiceCommand) =
            MonitorVoiceNote.hint(recording) { it !in off }.text
        assertEquals("Say “Camera, start”", hint(RecordingState.IDLE))
        assertEquals("Say “Camera, stop”", hint(RecordingState.RECORDING))
        assertEquals("Say “Camera, load next”", hint(RecordingState.IDLE, VoiceCommand.Start))
        assertEquals("Listening for Camera commands",
            hint(RecordingState.IDLE, VoiceCommand.Start, VoiceCommand.NextPreset))
        assertEquals("Listening for Camera commands", hint(RecordingState.RECORDING, VoiceCommand.Stop))
        assertEquals("Listening for Camera commands", hint(null))
    }

    @Test fun longSpeechShowsItsLastWords() {
        assertEquals("“Camera.”", MonitorVoiceNote.heard("Camera.").text)
        assertEquals("“…go again in two minutes”", MonitorVoiceNote.heard("we go again in two minutes").text)
    }
}
