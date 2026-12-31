import Foundation
import Observation
import OpenCineCore

public enum VoiceCommand: Equatable, Sendable {
    case start
    case stop
    case preset(Int)
    case nextPreset
    case previousPreset

    private static let phrases: [String: Self] = [
        "start": .start, "record": .start, "stop": .stop,
        "load next": .nextPreset, "load previous": .previousPreset,
    ]

    private static let spokenPresetNumbers = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9]

    public static func parse(_ utterance: String) -> Self? {
        let words = tokens(utterance)
        guard words.first == "camera" else { return nil }
        if let command = phrases[words.dropFirst().joined(separator: " ")] { return command }
        // Keep hyphens in preset phrases so a negative number cannot become a positive one.
        let preset = utterance.lowercased().split { $0.isWhitespace || ",.!?".contains($0) }
        guard preset.count == 3, preset[0] == "camera", preset[1] == "load" || preset[1] == "preset"
        else { return nil }
        let name = preset[2]
        if let number = spokenPresetNumbers[String(name)] { return .preset(number) }
        guard let number = Int32(name), number > 0, String(number) == name else { return nil }
        return .preset(Int(number))
    }

    /// The beginning of a command: the rest may follow after a short pause.
    package static func isUnfinished(_ utterance: String) -> Bool {
        [["camera"], ["camera", "load"], ["camera", "preset"]].contains(tokens(utterance))
    }

    package static func tokens(_ utterance: String) -> [Substring] {
        utterance.lowercased().split { $0.isWhitespace || ",.!?-".contains($0) }
    }

    public var changesSettings: Bool {
        switch self {
        case .preset, .nextPreset, .previousPreset: true
        case .start, .stop: false
        }
    }

    /// What the operator says for this command, in English in every interface language.
    package var spoken: String {
        switch self {
        case .start: "Camera, start"
        case .stop: "Camera, stop"
        case .preset(let number): "Camera, load \(number)"
        case .nextPreset: "Camera, load next"
        case .previousPreset: "Camera, load previous"
        }
    }

    package var recordingConfirmation: String? {
        switch self {
        case .start: MonitorVoiceCopy.recordingStarted
        case .stop: MonitorVoiceCopy.recordingStopped
        case .preset, .nextPreset, .previousPreset: nil
        }
    }

    public func allows(_ snapshot: CameraSnapshot) -> Bool {
        guard VoiceControlTarget(snapshot)?.recording == (self == .stop ? .recording : .idle)
        else { return false }
        switch self {
        case .start, .stop:
            let intent: CameraCommandIntent = self == .start ? .startRecording : .stopRecording
            return snapshot.rejection(of: CameraCommand(intent, preconditions: .init(snapshot)), at: .now()) == nil
        case .preset, .nextPreset, .previousPreset:
            return true
        }
    }
}

@available(macOS 14, *)
extension MonitorControlModel {
    /// The platform recognizer has already matched a phrase. Use the same editor, outcome and
    /// per-setting recall paths as manual control, with the caller's native queue admission.
    public func executeVoiceCommand(
        _ command: VoiceCommand, target: VoiceControlTarget, presets: CameraSettingsPresetsModel,
        admission: CommandDispatchAdmission
    ) async -> String {
        guard !recordPending, voiceTarget == target, let session,
            let fresh = await session.currentSnapshot(), voiceTarget == target,
            VoiceControlTarget(fresh) == target, command.allows(fresh), !recordPending
        else { return MonitorVoiceCopy.commandUnavailable }

        switch command {
        case .start, .stop:
            guard let editor = recordEditor(), editor.recording == (command == .stop),
                let receipt = await commitRecordAndWait(from: editor, admission: admission)
            else { return MonitorVoiceCopy.notSent }
            if receipt.stage == .confirmed, let confirmation = command.recordingConfirmation {
                return confirmation
            }
            return Self.note(for: receipt.stage, command == .stop ? localized("Stop") : localized("Record"))
                ?? MonitorVoiceCopy.notConfirmed
        case .preset(let number):
            let name = "Preset \(number)"
            guard let preset = presets.presets.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
                let recall = await presets.recall(preset, admission: admission)
            else { return MonitorVoiceCopy.unavailable(name) }
            return CameraSettingsPresetCopy.result(recall)
        case .nextPreset, .previousPreset:
            return await presets.recallAdjacent(next: command == .nextPreset, admission: admission)
        }
    }
}

/// The observed facts that retire a voice command while waiting for a native queue. Property
/// readbacks and timecode ticks leave the target intact, including during a preset recall.
public struct VoiceControlTarget: Equatable, Sendable {
    public let session: CameraSessionID
    public let epoch: ControlEpoch
    public let mode: CaptureMode
    public let recording: RecordingState?

    public init?(_ snapshot: CameraSnapshot) {
        guard snapshot.connection == .ready, snapshot.authority == .owner,
            snapshot.mode.validity == .valid, let mode = snapshot.mode.value, mode.role == .video
        else { return nil }
        session = snapshot.session
        epoch = snapshot.epoch
        self.mode = mode
        recording = snapshot.recording.origin == .cameraReported && snapshot.recording.validity == .valid
            ? snapshot.recording.value : nil
    }
}

/// Settings can suspend an armed microphone once. Recording updates do not change the
/// camera source, but switching session, authority epoch or capture mode retires it.
package struct VoiceListeningSession {
    private var source: VoiceControlTarget?
    package private(set) var paused = false
    package var armed: Bool { source != nil && !paused }

    package init() {}

    package mutating func arm(_ target: VoiceControlTarget) {
        source = target
        paused = false
    }

    package mutating func disarm() { self = .init() }

    package mutating func pauseForSettings() {
        if armed { paused = true }
    }

    package func matches(_ target: VoiceControlTarget?) -> Bool {
        guard let source, let target else { return false }
        return source.session == target.session && source.epoch == target.epoch && source.mode == target.mode
    }

    package mutating func takeResume(for target: VoiceControlTarget?, eligible: Bool) -> Bool {
        guard paused else { return false }
        defer { disarm() }
        return eligible && matches(target)
    }
}

/// A thread-safe revocation that can travel into a vendor's native command queue.
public final class VoiceCommandPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true

    @available(macOS 14, *)
    @MainActor
    public init(while permitted: () -> Bool) {
        let eligible = withObservationTracking(permitted, onChange: { [weak self] in self?.revoke() })
        if !eligible { revoke() }
    }

    public var isCurrent: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    public func revoke() {
        lock.lock()
        defer { lock.unlock() }
        active = false
    }
}

/// Decides when recognized words act: at the first hearing that is exactly a command, and once
/// per utterance. A recognizer rewrites the same audio: interim results grow until a final one
/// closes them. Times are seconds on one monotonic timeline. Kotlin twin: `VoiceUtteranceGate`.
public struct VoiceUtteranceGate: Sendable {
    public struct Utterance: Equatable, Sendable {
        public let command: VoiceCommand
        /// False for a command the operator turned off: say so, never send it.
        public let allowed: Bool

        public init(command: VoiceCommand, allowed: Bool) {
            self.command = command
            self.allowed = allowed
        }
    }

    private struct Words: Sendable {
        let text: String
        let end: Double
        let heardAt: Double
        let speechEnded: Bool
    }

    private struct Pending: Sendable {
        let command: VoiceCommand
        let words: [Substring]
        let end: Double
        let due: Double
    }

    private let settle: Double
    /// The interim words still being rewritten, and the final words they may continue.
    private var open: (text: String, end: Double)?
    private var closed: Words?
    private var pending: Pending?
    /// A command heard while another one still ran.
    private var waiting: Pending?
    private var actedThrough = -Double.infinity
    private var actedWords: [Substring] = []

    /// The words being heard, until they act.
    public private(set) var phrase: String?

    /// When `take` may return a command, while one waits for the rest of the sentence.
    public var dueAt: Double? { pending.flatMap { $0.due.isFinite ? $0.due : nil } }

    /// - Parameter settle: how long Start and Stop stand unchanged while speech may still go on.
    ///   It has to outlast the time between two interim results of the platform's recognizer.
    public init(settle: Double = 0.3) { self.settle = settle }

    /// - Parameter speechEnded: the operator had stopped talking by `end`.
    public mutating func hear(
        _ text: String, start: Double, end: Double, isFinal: Bool, speechEnded: Bool, now: Double
    ) {
        guard start.isFinite, end.isFinite, now.isFinite,
            start >= 0, end > start, end <= now, now - end <= 3
        else { return }
        let interim = open.flatMap { isFinal && $0.end >= end ? phrase : nil }
        var text = text
        if start < actedThrough {
            text = afterActedWords(text)
            if isFinal { (actedThrough, actedWords) = (end, []) }
        }
        if open == nil, let words = closed, !continues(words, end: end, now: now) { closed = nil }
        var heard = closed.map { $0.text + " " + text } ?? text
        if let interim, keeps(interim, over: heard) {
            heard = interim
        } else if VoiceCommand.tokens(text).isEmpty {
            if isFinal { open = nil }
            return
        }
        open = isFinal ? nil : (text, end)
        if isFinal { closed = Words(text: heard, end: end, heardAt: now, speechEnded: speechEnded) }
        phrase = heard.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let command = VoiceCommand.parse(heard) else { pending = nil; return }
        let words = VoiceCommand.tokens(heard)
        let due = now + wait(command, isFinal: isFinal, speechEnded: speechEnded)
        let earlier = pending?.words == words ? pending?.due : nil
        pending = Pending(command: command, words: words, end: end, due: min(due, earlier ?? due))
    }

    /// - Parameter running: the command that has no result yet. Another one waits for it; saying
    ///   the same one again changes nothing.
    public mutating func take(
        now: Double, running: VoiceCommand? = nil, allows: (VoiceCommand) -> Bool
    ) -> Utterance? {
        if let pending, now >= pending.due {
            (self.pending, closed, phrase) = (nil, nil, nil)
            (actedThrough, actedWords) = (pending.end, open.map { VoiceCommand.tokens($0.text) } ?? [])
            if pending.command != running { waiting = pending }
        }
        guard running == nil, let next = waiting else { return nil }
        waiting = nil
        guard now - next.end <= 3 else { return nil }
        return Utterance(command: next.command, allowed: allows(next.command))
    }

    /// Presets change settings and one can be the beginning of another: they wait for the final.
    private func wait(_ command: VoiceCommand, isFinal: Bool, speechEnded: Bool) -> Double {
        switch (isFinal, speechEnded) {
        case (true, true): 0
        case (true, false): command.changesSettings ? 0.45 : 0.15
        case (false, _) where command.changesSettings: .infinity
        case (false, true): 0.15
        case (false, false): settle
        }
    }

    /// A final result can spoil what its interim result heard right a moment earlier in the same
    /// audio: it drops the first words, or adds a word for the silence before them.
    private func keeps(_ interim: String, over final: String) -> Bool {
        VoiceCommand.parse(final) == nil
            && (VoiceCommand.parse(interim) != nil || VoiceCommand.isUnfinished(interim))
    }

    /// "Camera" can stand alone for two seconds. Other words only continue when the recognizer
    /// split a sentence, and then the next result follows at once.
    private func continues(_ words: Words, end: Double, now: Double) -> Bool {
        if VoiceCommand.isUnfinished(words.text) { return end - words.end <= 2 }
        return !words.speechEnded && now - words.heardAt <= 0.45
    }

    /// What follows a command that already acted in the same audio. A rewrite of the command
    /// itself leaves nothing, so it can neither repeat nor turn into another command.
    private func afterActedWords(_ text: String) -> String {
        let text = text.lowercased(), words = VoiceCommand.tokens(text)
        guard let last = actedWords.indices.last, words.count > actedWords.count,
            words.starts(with: actedWords)
        else { return "" }
        return String(text[words[last].endIndex...])
    }
}

/// Finds the end of speech from the microphone level, so the recognizer can finish the phrase
/// right away instead of at its next step. Speech stands out from the room, so a pause is a
/// level near the room's or far below the voice's.
package struct VoicePauseDetector: Sendable {
    private var time = 0.0
    private var room = Double.infinity
    private var voice = 0.0
    private var spoken = 0.0
    private var quietSince: Double?
    private var paused = false
    private var hasOpenWords = false

    package init() {}

    /// What the recognizer made of the audio so far. Closed before its first words, a phrase
    /// comes back as bare punctuation and the command is lost.
    package mutating func hear(_ text: String, isFinal: Bool) {
        hasOpenWords = !isFinal && !VoiceCommand.tokens(text).isEmpty
    }

    /// Adds the next stretch of audio and its RMS level. True once, when speech has ended and the
    /// recognizer has words to close.
    package mutating func append(level: Double, duration: Double) -> Bool {
        room = max(min(level, room * pow(10, 0.15 * duration)), 0.0001)
        voice = max(level, voice * pow(10, -0.3 * duration))
        defer { time += duration }
        guard level <= max(room * 3, voice * 0.1) else {
            spoken += duration
            (quietSince, paused) = (nil, false)
            return false
        }
        let since = quietSince ?? time
        quietSince = since
        // "Camera" alone is short: wait longer there, so the comma before the command does not
        // split the phrase.
        let pause = spoken < 0.6 ? 0.45 : 0.25
        if !paused, spoken >= 0.1, time + duration - since >= pause { (paused, spoken) = (true, 0) }
        guard paused, hasOpenWords else { return false }
        hasOpenWords = false
        return true
    }

    /// The operator stopped talking before `end` and has not spoken since.
    package func speechEnded(by end: Double) -> Bool { paused && end >= quietSince ?? .infinity }
}
