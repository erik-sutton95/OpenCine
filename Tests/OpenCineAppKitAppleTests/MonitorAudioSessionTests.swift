#if os(iOS)
    import AVFAudio
    import Testing

    @testable import OpenCineAppKitApple

    @MainActor
    struct MonitorAudioSessionTests {
        @Test func stoppingVoiceHandsPlaybackBackToTheArmedShutter() throws {
            let device = AudioDevice()
            let audio = MonitorAudioSession(device: device)
            try audio.startShutter()
            try audio.startVoice()
            try audio.startShutter()
            #expect(device.category == .playAndRecord)
            #expect(device.hapticsWhileRecording, "the operator feels the tap that confirms a command")

            try audio.stopVoice()
            try audio.stopVoice()
            #expect(!device.hapticsWhileRecording)
            #expect(device.category == .playback)
            #expect(device.categoryOptions == [.mixWithOthers])
            #expect(device.active && !device.wasDeactivated)
            try audio.stopShutter()
            #expect(!device.active)
        }

        @Test func shutterChangesDuringSpeechLeaveTheMicrophoneRunning() throws {
            let device = AudioDevice()
            device.category = .playback
            device.mode = .moviePlayback
            device.categoryOptions = [.mixWithOthers]
            let audio = MonitorAudioSession(device: device)
            try audio.startVoice()
            try audio.startShutter()
            #expect(device.category == .playAndRecord)
            try audio.stopShutter()
            #expect(device.active && !device.wasDeactivated)
            try audio.stopVoice()
            #expect(!device.active)
            #expect(device.category == .playback)
            #expect(device.mode == .moviePlayback)
            #expect(device.categoryOptions == [.mixWithOthers])
        }

        @Test func failedMicrophoneActivationRestoresTheShutter() throws {
            let device = AudioDevice()
            let audio = MonitorAudioSession(device: device)
            try audio.startShutter()
            device.refuseInput = true
            #expect(throws: AudioDevice.Refused.self) { try audio.startVoice() }
            #expect(device.category == .playback)
            #expect(device.active && !device.wasDeactivated)
            try audio.stopShutter()
            #expect(!device.active)
        }

        @Test func aPlayerThatTakesTheSessionKeepsItsAudioOnVoiceTeardown() throws {
            let device = AudioDevice()
            let audio = MonitorAudioSession(device: device)
            try audio.startShutter()
            try audio.startVoice()
            try device.setCategory(.playback, mode: .moviePlayback, options: [])
            try audio.stopVoice()
            try audio.stopShutter()
            #expect(device.active && !device.wasDeactivated)
            #expect(device.mode == .moviePlayback)
        }

        @Test func anInterruptionCanResumeOnlyTheShutterThatIsStillEnabled() throws {
            let device = AudioDevice()
            let audio = MonitorAudioSession(device: device)
            try audio.startShutter()
            try audio.startVoice()
            device.active = false
            try audio.stopVoice()
            #expect(!device.active)
            try audio.resumeShutter()
            #expect(device.active && device.category == .playback)
            try audio.stopShutter()
            try audio.resumeShutter()
            #expect(!device.active)
        }

        private final class AudioDevice: MonitorAudioDevice {
            var category = AVAudioSession.Category.soloAmbient
            var mode = AVAudioSession.Mode.default
            var categoryOptions: AVAudioSession.CategoryOptions = []
            struct Refused: Error {}
            var refuseInput = false
            var active = false
            var wasDeactivated = false
            var hapticsWhileRecording = false

            func setCategory(
                _ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
                options: AVAudioSession.CategoryOptions
            ) throws {
                self.category = category
                self.mode = mode
                categoryOptions = options
            }

            func setAllowHapticsAndSystemSoundsDuringRecording(_ inValue: Bool) throws {
                hapticsWhileRecording = inValue
            }

            func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
                if active && refuseInput && category == .playAndRecord { throw Refused() }
                self.active = active
                if !active { wasDeactivated = true }
            }
        }
    }
#endif
