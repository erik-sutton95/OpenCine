import OpenCineCore

/// What the monitor's Voice capsule says while the microphone is on. Kotlin twin: `MonitorVoiceNote`.
public struct MonitorVoiceNote: Equatable, Sendable {
    public enum Kind: Sendable {
        /// What to say now, or that listening is about to start.
        case hint
        /// The words as they are heard.
        case heard
        /// A command was taken; the camera has not answered yet.
        case accepted
        /// The camera's answer, or why Voice cannot act.
        case message
    }

    public let kind: Kind
    public let text: String

    public init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }

    /// How long the note stays; nil until another replaces it.
    package var holdSeconds: Double? {
        switch kind {
        case .hint, .accepted: nil
        case .heard: 1.5
        case .message: 2
        }
    }

    /// The last words heard, in quotes.
    package static func heard(_ phrase: String) -> Self {
        let words = phrase.split(whereSeparator: \.isWhitespace)
        return .init(.heard, "“\(words.count > 5 ? "…" : "")\(words.suffix(5).joined(separator: " "))”")
    }

    /// The command that fits the camera's state and is on in Settings.
    package static func hint(recording: RecordingState?, allows: (VoiceCommand) -> Bool) -> Self {
        let fitting: [VoiceCommand] = switch recording {
        case .idle: [.start, .nextPreset]
        case .recording: [.stop]
        case .transitioning, .error, nil: []
        }
        return .init(.hint, fitting.first(where: allows).map { MonitorVoiceCopy.say($0.spoken) }
            ?? MonitorVoiceCopy.listeningMessage)
    }
}

/// Operator copy for on-device voice commands. Kotlin twin: `MonitorVoiceCopy`.
package enum MonitorVoiceCopy {
    package static let title = localized("Voice control")
    package static let intro = localized("Tap Voice to listen for these commands.")
    // The quoted commands are spoken in English even when the interface uses another language.
    package static let startTitle = localized("Start recording")
    package static let startHelp = localized("“Camera, start” or “Camera, record”")
    package static let stopTitle = localized("Stop recording")
    package static let stopHelp = localized("“Camera, stop”")
    package static let presetTitle = localized("Recall preset")
    package static let presetHelp = localized("“Camera, load next” or “Camera, load previous” follows the preset list. “Camera, load three” loads Preset 3.")

    package static let listening = localized("Listening")
    package static let preparing = localized("Preparing")
    package static let off = localized("Off")
    package static let preparingMessage = localized("Preparing voice control…")
    package static let listeningMessage = localized("Listening for Camera commands")
    package static func say(_ command: String) -> String { localized("Say “\(command)”") }
    package static let downloading = localized("Downloading the English speech model…")
    package static let modelFailure = localized("Couldn’t download the English speech model. Connect to the internet and try again.")
    package static let languageUnavailable = localized("English speech recognition is unavailable on this device.")
    package static let permissionDenied = localized("Allow microphone access in Settings to use voice control.")
    package static let microphoneFailure = localized("Couldn’t start the microphone. Check your audio input and try again.")
    package static let noInput = localized("No compatible microphone input is available.")
    package static let inputChanged = localized("The microphone input changed. Tap Voice to try again.")
    package static let interrupted = localized("Microphone input was interrupted.")
    package static let recognizerFailure = localized("The speech recognizer stopped. Tap Voice to try again.")
    package static let ended = localized("Voice listening ended. Tap Voice to resume.")

    package static let disabled = localized("This voice command is disabled or unavailable.")
    package static let commandUnavailable = localized("Command unavailable in the current camera state.")
    package static let notSent = localized("The recording command was not sent.")
    package static let notConfirmed = localized("The recording command was not confirmed.")
    package static let recordingStarted = localized("Recording started.")
    package static let recordingStopped = localized("Recording stopped.")

    package static let lastPreset = localized("Already at the last preset.")
    package static let firstPreset = localized("Already at the first preset.")
    package static let recallUnavailable = localized("Preset recall is unavailable.")

    package static func unavailable(_ name: String) -> String { localized("\(name) is unavailable.") }
}
