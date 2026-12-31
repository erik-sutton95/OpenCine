#if os(iOS)
    import AVFAudio

    @MainActor
    protocol MonitorAudioDevice: AnyObject {
        var category: AVAudioSession.Category { get }
        var mode: AVAudioSession.Mode { get }
        var categoryOptions: AVAudioSession.CategoryOptions { get }
        func setCategory(
            _ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
            options: AVAudioSession.CategoryOptions) throws
        func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws
        func setAllowHapticsAndSystemSoundsDuringRecording(_ inValue: Bool) throws
    }

    extension AVAudioSession: MonitorAudioDevice {}

    /// One live monitor shares the output route. Voice needs input as well, so it selects
    /// the category while listening. The last user to leave releases the session.
    @MainActor
    final class MonitorAudioSession {
        private typealias Configuration = (
            category: AVAudioSession.Category, mode: AVAudioSession.Mode,
            options: AVAudioSession.CategoryOptions
        )
        private let device: any MonitorAudioDevice
        private var beforeVoice: Configuration?
        private var shutterActive = false

        init(device: any MonitorAudioDevice = AVAudioSession.sharedInstance()) {
            self.device = device
        }

        func startShutter() throws {
            if beforeVoice == nil {
                try device.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try device.setActive(true, options: [])
            }
            shutterActive = true
        }

        private var ownsPlayback: Bool {
            beforeVoice == nil && device.category == .playback && device.mode == .default
                && device.categoryOptions.contains(.mixWithOthers)
        }

        func resumeShutter() throws {
            if shutterActive && ownsPlayback { try device.setActive(true, options: []) }
        }

        func stopShutter() throws {
            guard shutterActive else { return }
            shutterActive = false
            if ownsPlayback { try device.setActive(false, options: .notifyOthersOnDeactivation) }
        }

        func startVoice() throws {
            let saved: Configuration = (device.category, device.mode, device.categoryOptions)
            try device.setCategory(
                .playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
            do {
                try device.setActive(true, options: [])
                // The tap that confirms a command is felt only with this: an open microphone mutes it.
                try? device.setAllowHapticsAndSystemSoundsDuringRecording(true)
                beforeVoice = saved
            } catch {
                try? device.setCategory(saved.category, mode: saved.mode, options: saved.options)
                throw error
            }
        }

        func stopVoice() throws {
            guard let saved = beforeVoice else { return }
            beforeVoice = nil
            try? device.setAllowHapticsAndSystemSoundsDuringRecording(false)
            // A clip player may already have taken over while speech was finishing.
            guard device.category == .playAndRecord else { return }
            if shutterActive {
                try device.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            } else {
                defer {
                    try? device.setCategory(
                        saved.category, mode: saved.mode, options: saved.options)
                }
                try device.setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }
#endif
