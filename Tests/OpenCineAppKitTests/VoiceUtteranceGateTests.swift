import OpenCineAppKit
import OpenCineCore
import Testing

/// Kotlin twin: `VoiceUtteranceGateTest`, the same cases.
@Suite struct VoiceUtteranceGateTests {
    private var gate = VoiceUtteranceGate(settle: 0.3)

    /// Hears one result at the moment its audio ends.
    private mutating func hear(_ text: String, _ start: Double, _ end: Double, final: Bool = false,
        ended: Bool = false, now: Double? = nil) {
        gate.hear(text, start: start, end: end, isFinal: final, speechEnded: ended, now: now ?? end)
    }

    private mutating func take(_ now: Double) -> VoiceCommand? { gate.take(now: now) { _ in true }?.command }

    @Test(arguments: [("Camera, start", VoiceCommand.start), ("Camera record", .start), ("Camera stop.", .stop)])
    mutating func anInterimCommandActsOnceWithoutWaitingForTheFinal(phrase: String, command: VoiceCommand) {
        hear("Camera", 0, 0.6)
        #expect(gate.phrase == "Camera")
        #expect(gate.dueAt == nil)
        hear(phrase, 0, 1)
        hear(phrase, 0, 1.2)
        #expect(gate.dueAt == 1.3, "an unchanged repeat keeps the first hearing's time")
        #expect(take(1.29) == nil)
        #expect(take(1.3) == command)
        #expect(gate.phrase == nil)
        hear(phrase, 0, 1.4)
        hear(phrase, 0, 1.9, final: true, ended: true)
        #expect(take(9) == nil)
    }

    @Test mutating func aFinalAfterTheOperatorStoppedActsAtOnce() {
        hear("Camera, stop.", 0, 1.2, final: true, ended: true, now: 1.25)
        #expect(take(1.25) == .stop)
    }

    /// Finals the on-device recognizer returned milliseconds after the exact interim words.
    @Test(arguments: [("Camera stop", ".", VoiceCommand.stop), ("Camera stop.", ". stop.", .stop),
        ("Camera, start.", ", you.. Camera, start.", .start), ("Camera stop", "Camera stock.", .stop),
        ("Camera load 3", ". load 3.", .preset(3)), ("Camera start", "Camera, stop.", .stop)])
    mutating func aSpoiledFinalKeepsTheInterimWordsOfTheSameAudio(interim: String, final: String, command: VoiceCommand) {
        hear(interim, 0.6, 1.3, ended: true)
        hear(final, 0.7, 1.3, final: true, ended: true)
        #expect(take(1.3) == command)
        hear(interim, 2, 2.6)
        hear("Camera is on the table.", 2, 3, final: true, ended: true)
        #expect(take(3) == nil, "this final heard more than the interim")
    }

    @Test mutating func aSentenceThatGrowsDoesNotAct() {
        hear("Camera start", 0, 1)
        hear("Camera start is what I say", 0, 1.25)
        #expect(take(2) == nil)
        hear("Camera start is what I say.", 0, 2, final: true, ended: true)
        #expect(take(3) == nil)
    }

    @Test mutating func aSentenceSplitAcrossTwoResultsDoesNotAct() {
        hear("Camera stop.", 0, 1, final: true)
        hear("After", 1, 1.1)
        #expect(take(2) == nil)
        hear("I told the", 3, 4, final: true)
        hear("camera stop.", 4, 4.2, final: true, ended: true)
        #expect(take(5) == nil)
    }

    @Test mutating func theWakeWordCanStandAloneBeforeItsCommand() {
        hear("Camera.", 0, 0.7, final: true, ended: true)
        #expect(take(1.5) == nil)
        hear("Stop", 1.5, 2)
        #expect(gate.phrase == "Camera. Stop")
        #expect(take(2.3) == .stop)
        hear("Camera.", 4, 4.7, final: true, ended: true)
        hear("Stop.", 6.5, 7, final: true, ended: true)
        #expect(take(7) == nil, "too long after the wake word")
        hear("Stop.", 8, 8.5, final: true, ended: true)
        #expect(take(9) == nil)
    }

    @Test mutating func theSameCommandActsAgainOnceItIsSaidAgain() {
        hear("Camera start", 0, 1)
        #expect(take(1.3) == .start)
        hear("Camera, start.", 0, 1.6, final: true, ended: true)
        hear("Camera start", 1.6, 3)
        #expect(take(3.3) == .start)
    }

    @Test mutating func stopDirectlyAfterStartActsInTheSameOrTheNextResult() {
        hear("Camera start", 0, 1)
        #expect(take(1.3) == .start)
        hear("Camera, start camera", 0, 1.6)
        #expect(gate.phrase == "camera")
        hear("Camera, start. Camera, stop", 0, 2)
        #expect(take(2.3) == .stop)
        hear("Camera, start. Camera, stop.", 0, 2.6, final: true, ended: true)
        #expect(take(3) == nil)
        hear("Camera start", 2.6, 4)
        #expect(take(4.3) == .start)
    }

    @Test mutating func aCommandHeardWhileAnotherRunsWaitsForItsResult() {
        hear("Camera, start.", 0, 1, final: true, ended: true)
        #expect(take(1) == .start)
        hear("Camera, start.", 1, 2, final: true, ended: true)
        #expect(gate.take(now: 2, running: .start) { _ in true } == nil)
        #expect(take(2.1) == nil, "saying the same again while it runs changes nothing")
        hear("Camera, stop.", 2, 3, final: true, ended: true)
        #expect(gate.take(now: 3, running: .start) { _ in true } == nil)
        hear("All right.", 3, 3.5, final: true, ended: true)
        #expect(take(3.6) == .stop)
        hear("Camera, start.", 4, 5, final: true, ended: true)
        #expect(gate.take(now: 5, running: .stop) { _ in true } == nil)
        #expect(take(8.1) == nil, "too late to act on")
    }

    @Test mutating func aLaterRewriteOfTheSameAudioCannotTriggerAnotherCommand() {
        hear("Camera start", 0, 1)
        hear("Camera start", 0, 1.2)
        #expect(take(1.3) == .start)
        hear("Camera stop", 0, 1.4)
        // This final closes less audio than the interim covered: the next words still count.
        hear("Camera, stop.", 0, 1.1, final: true, ended: true, now: 1.8)
        #expect(take(1.9) == nil)
        hear("Camera stop", 1.1, 3)
        #expect(take(3.3) == .stop)
        hear("Camera.", 1.1, 2.3, final: true, ended: true, now: 3.4)
        hear("Stop.", 2.3, 3, final: true, ended: true, now: 3.4)
        #expect(take(4) == nil)
    }

    @Test mutating func staleAndMalformedAudioNeverActs() {
        hear("Camera start", 0, 1, final: true, ended: true, now: 4.1)
        hear("Camera start", 5, 6, final: true, ended: true, now: 5.5)
        hear("Camera start", 6, 6, final: true, ended: true)
        hear("Camera start", 6, .nan, final: true, ended: true, now: 7)
        #expect(take(7) == nil)
        hear("Camera start", 8, 9)
        #expect(take(12.1) == nil, "found only after the moment had passed")
        #expect(take(12.2) == nil)
    }

    @Test mutating func aDisabledCommandIsReportedOnceAndNotAllowed() {
        hear("Camera, start", 0, 1, final: true, ended: true)
        let heard = gate.take(now: 1) { $0 != .start }
        #expect(heard == .init(command: .start, allowed: false))
        #expect(gate.take(now: 1) { _ in true } == nil)
    }

    @Test mutating func aPresetWaitsForItsFinalWords() {
        hear("Camera load", 0, 0.8, final: true, ended: true)
        hear("three", 0.8, 1.4)
        #expect(gate.dueAt == nil)
        hear("three.", 0.8, 1.6, final: true, ended: true)
        #expect(take(1.6) == .preset(3))
        hear("Camera, load next.", 3, 4, final: true)
        #expect(take(4.4) == nil)
        #expect(take(4.45) == .nextPreset)
        hear("Camera, load -3.", 6, 7, final: true, ended: true)
        #expect(take(8) == nil)
    }
}

@Suite struct VoicePauseDetectorTests {
    /// Feeds 20 ms steps and returns the times at which the phrase can be closed. The recognizer
    /// gives its first words at `wordsAt`.
    private func pauses(_ stretches: [(level: Double, seconds: Double)], wordsAt: Double = 0.02,
        in detector: inout VoicePauseDetector) -> [Double] {
        var time = 0.0, found: [Double] = []
        for stretch in stretches {
            for _ in 0..<Int((stretch.seconds / 0.02).rounded()) {
                time += 0.02
                if abs(time - wordsAt) < 0.01 { detector.hear("Camera", isFinal: false) }
                if detector.append(level: stretch.level, duration: 0.02) { found.append((time * 100).rounded() / 100) }
            }
        }
        return found
    }

    @Test(arguments: [0.0, 0.002, 0.01, 0.04])
    func findsTheEndOfSpeechInAQuietAndALoudRoom(room: Double) {
        var detector = VoicePauseDetector()
        // "Camera", a comma, "start".
        let found = pauses([(room, 1), (0.2, 0.4), (room, 0.36), (0.2, 0.4), (room, 2)], in: &detector)
        #expect(found.count == 1, "the comma is no pause")
        #expect(abs((found.first ?? 0) - 2.41) < 0.021)
        #expect(detector.speechEnded(by: 2.2))
        #expect(!detector.speechEnded(by: 2.1), "a result that stops before the last word")
        _ = detector.append(level: 0.2, duration: 0.02)
        #expect(!detector.speechEnded(by: 4.2), "talking again")
    }

    @Test func aSingleWordEndsAfterALongerPause() {
        var detector = VoicePauseDetector()
        let found = pauses([(0.002, 1), (0.2, 0.4), (0.002, 2)], in: &detector)
        #expect(found.count == 1 && abs((found.first ?? 0) - 1.85) < 0.021)
    }

    /// Closed before its first words, a phrase came back as "..." and the command was lost.
    @Test func aPhraseIsNotClosedBeforeItsFirstWords() {
        var late = VoicePauseDetector()
        let found = pauses([(0.002, 1), (0.2, 0.8), (0.002, 2)], wordsAt: 2.5, in: &late)
        #expect(found.count == 1 && abs((found.first ?? 0) - 2.5) < 0.021)

        var none = VoicePauseDetector()
        #expect(pauses([(0.002, 1), (0.2, 0.8), (0.002, 2)], wordsAt: 9, in: &none).isEmpty)
        #expect(none.speechEnded(by: 3), "the gate still knows that speech ended")
        none.hear("...", isFinal: false)
        let closes = none.append(level: 0.002, duration: 0.02)
        #expect(!closes, "no words")

        var resumed = VoicePauseDetector()
        #expect(pauses([(0.002, 1), (0.2, 0.8), (0.002, 0.4), (0.2, 1)], wordsAt: 2.4, in: &resumed).isEmpty,
            "never in the middle of the next words")

        var closed = VoicePauseDetector()
        closed.hear("Camera, start.", isFinal: true)
        #expect(pauses([(0.002, 1), (0.2, 0.8), (0.002, 2)], wordsAt: 9, in: &closed).isEmpty,
            "a final result left nothing open")
    }

    @Test func noiseWithoutSpeechIsNoPause() {
        var detector = VoicePauseDetector()
        #expect(pauses([(0.05, 3), (0.08, 3), (0.05, 3)], in: &detector).isEmpty)
        #expect(!detector.speechEnded(by: 9))
    }
}

/// Kotlin twin: `MonitorVoiceNoteTest`.
@Suite struct MonitorVoiceHintTests {
    @Test func theHintNamesTheCommandThatWorksNow() {
        func hint(_ recording: RecordingState?, off: [VoiceCommand] = []) -> String {
            MonitorVoiceNote.hint(recording: recording) { !off.contains($0) }.text
        }
        #expect(hint(.idle) == "Say “Camera, start”")
        #expect(hint(.recording) == "Say “Camera, stop”")
        #expect(hint(.idle, off: [.start]) == "Say “Camera, load next”")
        #expect(hint(.idle, off: [.start, .nextPreset]) == "Listening for Camera commands")
        #expect(hint(.recording, off: [.stop]) == "Listening for Camera commands")
        #expect(hint(nil) == "Listening for Camera commands")
    }

    @Test func longSpeechShowsItsLastWords() {
        #expect(MonitorVoiceNote.heard("Camera.").text == "“Camera.”")
        #expect(MonitorVoiceNote.heard("we go again in two minutes").text == "“…go again in two minutes”")
    }
}
