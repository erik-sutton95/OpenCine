package com.opencapture.opencine.appkit

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** Swift twin: `VoiceUtteranceGateTests`, the same cases. */
class VoiceUtteranceGateTest {
    private var gate = VoiceUtteranceGate(settle = 0.3)

    /** Hears one result at the moment its audio ends. */
    private fun hear(text: String, start: Double, end: Double, final: Boolean = false, ended: Boolean = false,
        now: Double = end) = gate.hear(text, start, end, final, ended, now)

    private fun take(now: Double): VoiceCommand? = gate.take(now) { true }?.command

    @Test fun anInterimCommandActsOnceWithoutWaitingForTheFinal() {
        for ((phrase, command) in listOf("Camera, start" to VoiceCommand.Start, "Camera record" to VoiceCommand.Start,
            "Camera stop." to VoiceCommand.Stop)) {
            gate = VoiceUtteranceGate(settle = 0.3)
            hear("Camera", 0.0, 0.6)
            assertEquals("Camera", gate.phrase)
            assertNull(gate.dueAt)
            hear(phrase, 0.0, 1.0)
            hear(phrase, 0.0, 1.2)
            assertEquals(1.3, gate.dueAt, "an unchanged repeat keeps the first hearing's time")
            assertNull(take(1.29))
            assertEquals(command, take(1.3))
            assertNull(gate.phrase)
            hear(phrase, 0.0, 1.4)
            hear(phrase, 0.0, 1.9, final = true, ended = true)
            assertNull(take(9.0))
        }
    }

    @Test fun aFinalAfterTheOperatorStoppedActsAtOnce() {
        hear("Camera, stop.", 0.0, 1.2, final = true, ended = true, now = 1.25)
        assertEquals(VoiceCommand.Stop, take(1.25))
    }

    /** Finals the on-device recognizer returned milliseconds after the exact interim words. */
    @Test fun aSpoiledFinalKeepsTheInterimWordsOfTheSameAudio() {
        for ((interim, final, command) in listOf(Triple("Camera stop", ".", VoiceCommand.Stop),
            Triple("Camera stop.", ". stop.", VoiceCommand.Stop),
            Triple("Camera, start.", ", you.. Camera, start.", VoiceCommand.Start),
            Triple("Camera stop", "Camera stock.", VoiceCommand.Stop),
            Triple("Camera load 3", ". load 3.", VoiceCommand.Preset(3)),
            Triple("Camera start", "Camera, stop.", VoiceCommand.Stop))) {
            gate = VoiceUtteranceGate(settle = 0.3)
            hear(interim, 0.6, 1.3, ended = true)
            hear(final, 0.7, 1.3, final = true, ended = true)
            assertEquals(command, take(1.3), final)
            hear(interim, 2.0, 2.6)
            hear("Camera is on the table.", 2.0, 3.0, final = true, ended = true)
            assertNull(take(3.0), "this final heard more than the interim")
        }
    }

    @Test fun aSentenceThatGrowsDoesNotAct() {
        hear("Camera start", 0.0, 1.0)
        hear("Camera start is what I say", 0.0, 1.25)
        assertNull(take(2.0))
        hear("Camera start is what I say.", 0.0, 2.0, final = true, ended = true)
        assertNull(take(3.0))
    }

    @Test fun aSentenceSplitAcrossTwoResultsDoesNotAct() {
        hear("Camera stop.", 0.0, 1.0, final = true)
        hear("After", 1.0, 1.1)
        assertNull(take(2.0))
        hear("I told the", 3.0, 4.0, final = true)
        hear("camera stop.", 4.0, 4.2, final = true, ended = true)
        assertNull(take(5.0))
    }

    @Test fun theWakeWordCanStandAloneBeforeItsCommand() {
        hear("Camera.", 0.0, 0.7, final = true, ended = true)
        assertNull(take(1.5))
        hear("Stop", 1.5, 2.0)
        assertEquals("Camera. Stop", gate.phrase)
        assertEquals(VoiceCommand.Stop, take(2.3))
        hear("Camera.", 4.0, 4.7, final = true, ended = true)
        hear("Stop.", 6.5, 7.0, final = true, ended = true)
        assertNull(take(7.0), "too long after the wake word")
        hear("Stop.", 8.0, 8.5, final = true, ended = true)
        assertNull(take(9.0))
    }

    @Test fun theSameCommandActsAgainOnceItIsSaidAgain() {
        hear("Camera start", 0.0, 1.0)
        assertEquals(VoiceCommand.Start, take(1.3))
        hear("Camera, start.", 0.0, 1.6, final = true, ended = true)
        hear("Camera start", 1.6, 3.0)
        assertEquals(VoiceCommand.Start, take(3.3))
    }

    @Test fun stopDirectlyAfterStartActsInTheSameOrTheNextResult() {
        hear("Camera start", 0.0, 1.0)
        assertEquals(VoiceCommand.Start, take(1.3))
        hear("Camera, start camera", 0.0, 1.6)
        assertEquals("camera", gate.phrase)
        hear("Camera, start. Camera, stop", 0.0, 2.0)
        assertEquals(VoiceCommand.Stop, take(2.3))
        hear("Camera, start. Camera, stop.", 0.0, 2.6, final = true, ended = true)
        assertNull(take(3.0))
        hear("Camera start", 2.6, 4.0)
        assertEquals(VoiceCommand.Start, take(4.3))
    }

    @Test fun aCommandHeardWhileAnotherRunsWaitsForItsResult() {
        hear("Camera, start.", 0.0, 1.0, final = true, ended = true)
        assertEquals(VoiceCommand.Start, take(1.0))
        hear("Camera, start.", 1.0, 2.0, final = true, ended = true)
        assertNull(gate.take(2.0, running = VoiceCommand.Start) { true })
        assertNull(take(2.1), "saying the same again while it runs changes nothing")
        hear("Camera, stop.", 2.0, 3.0, final = true, ended = true)
        assertNull(gate.take(3.0, running = VoiceCommand.Start) { true })
        hear("All right.", 3.0, 3.5, final = true, ended = true)
        assertEquals(VoiceCommand.Stop, take(3.6))
        hear("Camera, start.", 4.0, 5.0, final = true, ended = true)
        assertNull(gate.take(5.0, running = VoiceCommand.Stop) { true })
        assertNull(take(8.1), "too late to act on")
    }

    @Test fun aLaterRewriteOfTheSameAudioCannotTriggerAnotherCommand() {
        hear("Camera start", 0.0, 1.0)
        hear("Camera start", 0.0, 1.2)
        assertEquals(VoiceCommand.Start, take(1.3))
        hear("Camera stop", 0.0, 1.4)
        // This final closes less audio than the interim covered: the next words still count.
        hear("Camera, stop.", 0.0, 1.1, final = true, ended = true, now = 1.8)
        assertNull(take(1.9))
        hear("Camera stop", 1.1, 3.0)
        assertEquals(VoiceCommand.Stop, take(3.3))
        hear("Camera.", 1.1, 2.3, final = true, ended = true, now = 3.4)
        hear("Stop.", 2.3, 3.0, final = true, ended = true, now = 3.4)
        assertNull(take(4.0))
    }

    @Test fun staleAndMalformedAudioNeverActs() {
        hear("Camera start", 0.0, 1.0, final = true, ended = true, now = 4.1)
        hear("Camera start", 5.0, 6.0, final = true, ended = true, now = 5.5)
        hear("Camera start", 6.0, 6.0, final = true, ended = true)
        hear("Camera start", 6.0, Double.NaN, final = true, ended = true, now = 7.0)
        assertNull(take(7.0))
        hear("Camera start", 8.0, 9.0)
        assertNull(take(12.1), "found only after the moment had passed")
        assertNull(take(12.2))
    }

    @Test fun aDisabledCommandIsReportedOnceAndNotAllowed() {
        hear("Camera, start", 0.0, 1.0, final = true, ended = true)
        assertEquals(VoiceUtteranceGate.Utterance(VoiceCommand.Start, allowed = false),
            gate.take(1.0) { it != VoiceCommand.Start })
        assertNull(take(1.0))
    }

    @Test fun aPresetWaitsForItsFinalWords() {
        hear("Camera load", 0.0, 0.8, final = true, ended = true)
        hear("three", 0.8, 1.4)
        assertNull(gate.dueAt)
        hear("three.", 0.8, 1.6, final = true, ended = true)
        assertEquals(VoiceCommand.Preset(3), take(1.6))
        hear("Camera, load next.", 3.0, 4.0, final = true)
        assertNull(take(4.4))
        assertEquals(VoiceCommand.NextPreset, take(4.45))
        hear("Camera, load -3.", 6.0, 7.0, final = true, ended = true)
        assertNull(take(8.0))
    }
}
