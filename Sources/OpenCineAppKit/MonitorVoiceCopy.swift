/// Operator copy for on-device voice commands. Kotlin twin: `MonitorVoiceCopy`.
package enum MonitorVoiceCopy {
    package static let title = "Voice control"
    package static let intro = "Tap Voice to listen for these commands."
    package static let startTitle = "Start recording"
    package static let startHelp = "“Camera, start” or “Camera, record”"
    package static let stopTitle = "Stop recording"
    package static let stopHelp = "“Camera, stop”"
    package static let presetTitle = "Recall preset"
    package static let presetHelp = "“Camera, load next” or “Camera, load previous” follows the preset list. “Camera, load three” loads Preset 3."

    package static let listening = "Listening"
    package static let preparing = "Preparing"
    package static let off = "Off"
    package static let preparingMessage = "Preparing voice control…"
    package static let listeningMessage = "Listening for Camera commands"
    package static let downloading = "Downloading the English speech model…"
    package static let modelFailure = "Couldn’t download the English speech model. Connect to the internet and try again."
    package static let languageUnavailable = "English speech recognition is unavailable on this iPhone."
    package static let permissionDenied = "Allow microphone access in Settings to use voice control."
    package static let microphoneFailure = "Couldn’t start the microphone. Check your audio input and try again."
    package static let noInput = "No compatible microphone input is available."
    package static let inputChanged = "The microphone input changed. Tap Voice to try again."
    package static let interrupted = "Microphone input was interrupted."
    package static let recognizerFailure = "The speech recognizer stopped. Tap Voice to try again."
    package static let ended = "Voice listening ended. Tap Voice to resume."

    package static let disabled = "This voice command is disabled or unavailable."
    package static let commandUnavailable = "Command unavailable in the current camera state."
    package static let notSent = "The recording command was not sent."
    package static let notConfirmed = "The recording command was not confirmed."
    package static let recordingStarted = "Recording started."
    package static let recordingStopped = "Recording stopped."

    package static let lastPreset = "Already at the last preset."
    package static let firstPreset = "Already at the first preset."
    package static let recallUnavailable = "Preset recall is unavailable."

    package static func unavailable(_ name: String) -> String { "\(name) is unavailable." }
}
