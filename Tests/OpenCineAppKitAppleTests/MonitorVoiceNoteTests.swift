#if os(iOS)
import Observation
import OpenCineAppKit
import OpenCineCoreTestSupport
import Testing

@testable import OpenCineAppKitApple

@Suite struct MonitorVoiceNoteTests {
    @MainActor private func control(_ clock: ManualHostClock = ManualHostClock()) -> MonitorVoiceControl {
        MonitorVoiceControl(preferences: .init(storage: .standard), feedbackClock: clock.clock)
    }

    @MainActor @Test func liveWordsNeverCoverACommandOrItsAnswer() {
        let control = control()
        control.showHeard("Camera")
        #expect(control.note == .init(.heard, "“Camera”"))
        control.show(.init(.accepted, "Camera, start"))
        control.showHeard("and now")
        #expect(control.note == .init(.accepted, "Camera, start"))
        control.show(.init(.message, "Recording started."))
        control.showHeard("and now")
        #expect(control.note?.text == "Recording started.")
        control.disarm()
        #expect(control.note == nil)
    }

    @MainActor @Test(arguments: [VoiceCommand.start, .stop])
    func recordingConfirmationExpiresAfterTwoSeconds(command: VoiceCommand) async throws {
        let clock = ManualHostClock()
        let control = control(clock)
        let confirmation = try #require(command.recordingConfirmation)
        control.show(.init(.message, confirmation))
        try await clock.waitForSleeps(1)

        clock.advance(by: .milliseconds(1_999))
        #expect(clock.pendingSleeps == 1)
        #expect(control.note?.text == confirmation)

        await finishConfirmation(on: control, clock: clock)
        #expect(control.note == nil)
    }

    @MainActor
    private func finishConfirmation(on control: MonitorVoiceControl, clock: ManualHostClock) async {
        let (changes, completion) = AsyncStream<Void>.makeStream()
        withObservationTracking { _ = control.note } onChange: { completion.finish() }
        clock.advance(by: .milliseconds(1))
        for await _ in changes {}
    }

    @MainActor @Test func replacementFailureCancelsThePreviousConfirmationTimer() async throws {
        let clock = ManualHostClock()
        let control = control(clock)
        control.show(.init(.message, "Recording started."))
        try await clock.waitForSleeps(1)
        clock.advance(by: .seconds(1))
        let failure = "The recording command was not confirmed."
        control.show(.init(.message, failure))
        try await clock.waitForSleeps(1)
        clock.advance(by: .milliseconds(1_999))
        #expect(control.note?.text == failure)
        await finishConfirmation(on: control, clock: clock)
        #expect(control.note == nil)
    }
}
#endif
