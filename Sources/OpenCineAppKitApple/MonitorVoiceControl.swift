#if os(iOS)
import AVFAudio
import CoreMedia
import Foundation
import Observation
import OpenCineAppKit
import OpenCineCore
import os
import Speech
import SwiftUI

@MainActor
@Observable
public final class MonitorVoiceControl {
    public typealias Execute = @MainActor (VoiceCommand, VoiceCommandPermit, VoiceControlTarget) async -> String

    private enum Stage {
        case model
        case microphone
        case recognizer

        var failureMessage: String {
            switch self {
            case .model: MonitorVoiceCopy.modelFailure
            case .microphone: MonitorVoiceCopy.microphoneFailure
            case .recognizer: MonitorVoiceCopy.recognizerFailure
            }
        }
    }

    /// What to show now; `MonitorVoiceTool.note` adds what to say while nothing is heard.
    public private(set) var note: MonitorVoiceNote?
    public private(set) var listening = false
    public var armed: Bool { session.armed }
    public let preferences: MonitorVoicePreferences
    let monitorAudio = MonitorAudioSession()
    fileprivate var session = VoiceListeningSession()
    @ObservationIgnored private var lifetime: VoiceCommandPermit?
    @ObservationIgnored private var speechTask: Task<Void, Never>?
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var phraseTask: Task<Void, Never>?
    @ObservationIgnored private var noteTask: Task<Void, Never>?
    @ObservationIgnored private var gate = VoiceUtteranceGate()
    @ObservationIgnored private var running: VoiceCommand?
    @ObservationIgnored private var stopInput: (() -> Void)?
    private let feedbackClock: HostClock

    public convenience init(preferences: MonitorVoicePreferences) {
        self.init(preferences: preferences, feedbackClock: .live)
    }

    init(preferences: MonitorVoicePreferences, feedbackClock: HostClock) {
        self.preferences = preferences
        self.feedbackClock = feedbackClock
    }

    public static var supported: Bool {
        if #available(iOS 26, *) { SpeechTranscriber.isAvailable } else { false }
    }

    public func toggle(target: VoiceControlTarget, execute: @escaping Execute) {
        if armed {
            disarm()
            return
        }
        guard #available(iOS 26, *), Self.supported, preferences.hasEnabledAction else { return }
        let arm = VoiceCommandPermit(while: { true })
        lifetime = arm
        session.arm(target)
        show(.init(.hint, MonitorVoiceCopy.preparingMessage))
        speechTask = Task { [weak self] in
            guard let self else { return }
            var stage = Stage.model
            do {
                try await recognize(arm: arm, stage: &stage) { await execute($0, arm, target) }
                if arm.isCurrent { disarm(message: MonitorVoiceCopy.ended) }
            } catch {
                guard arm.isCurrent else { return }
                disarm(message: stage.failureMessage)
            }
        }
    }

    public func disarm() { disarm(message: nil) }

    fileprivate func pauseForSettings() {
        guard armed else { return }
        session.pauseForSettings()
        stopListening()
    }

    private func disarm(message: String?) {
        session.disarm()
        stopListening()
        if let message { show(.init(.message, message)) }
    }

    private func stopListening() {
        lifetime?.revoke()
        lifetime = nil
        speechTask?.cancel()
        speechTask = nil
        commandTask?.cancel()
        commandTask = nil
        running = nil
        phraseTask?.cancel()
        phraseTask = nil
        show(nil)
        stopInput?()
        stopInput = nil
        try? monitorAudio.stopVoice()
        listening = false
    }

    func show(_ note: MonitorVoiceNote?) {
        noteTask?.cancel()
        noteTask = nil
        self.note = note
        guard let hold = note?.holdSeconds else { return }
        noteTask = Task { [weak self, feedbackClock] in
            do { try await feedbackClock.sleep(.seconds(hold)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.show(nil)
        }
    }

    #if DEBUG
        /// The listening screen without a microphone, for review launches.
        public func review(_ note: MonitorVoiceNote?, target: VoiceControlTarget) {
            session.arm(target)
            listening = true
            self.note = note
        }
    #endif

    /// Live words never cover a command that was taken or the camera's answer to it.
    func showHeard(_ phrase: String) {
        guard note?.kind != .accepted, note?.kind != .message else { return }
        show(.heard(phrase))
    }

    /// Runs what the gate releases now, or looks again when a waiting command is due. `clock` is
    /// the recognizer's timeline.
    private func act(
        arm: VoiceCommandPermit, clock: @escaping @MainActor () -> Double,
        execute: @escaping @MainActor (VoiceCommand) async -> String
    ) {
        phraseTask?.cancel()
        phraseTask = nil
        guard arm.isCurrent else { return }
        guard let heard = gate.take(now: clock(), running: running, allows: preferences.allows) else {
            guard let due = gate.dueAt else { return }
            phraseTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(due - clock())) } catch { return }
                self?.act(arm: arm, clock: clock, execute: execute)
            }
            return
        }
        guard heard.allowed else {
            show(.init(.message, MonitorVoiceCopy.disabled))
            return
        }
        running = heard.command
        show(.init(.accepted, heard.command.spoken))
        commandTask = Task { [weak self] in
            guard arm.isCurrent, !Task.isCancelled else { return }
            let result = await execute(heard.command)
            guard let self, arm.isCurrent else { return }
            running = nil
            show(.init(.message, result))
            act(arm: arm, clock: clock, execute: execute)
        }
    }

    @available(iOS 26, *)
    private func recognize(
        arm: VoiceCommandPermit, stage: inout Stage,
        execute: @escaping @MainActor (VoiceCommand) async -> String
    ) async throws {
        guard await AVAudioApplication.requestRecordPermission() else {
            if arm.isCurrent { disarm(message: MonitorVoiceCopy.permissionDenied) }
            return
        }
        try Task.checkCancellation()
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            if arm.isCurrent { disarm(message: MonitorVoiceCopy.languageUnavailable) }
            return
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
        if await AssetInventory.status(forModules: [transcriber]) != .installed {
            try Task.checkCancellation()
            show(.init(.hint, MonitorVoiceCopy.downloading))
            if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await installation.downloadAndInstall()
            }
            guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
                if arm.isCurrent { disarm(message: Stage.model.failureMessage) }
                return
            }
        }
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else { return }
        stage = .microphone
        try monitorAudio.startVoice()

        let engine = AVAudioEngine()
        let node = engine.inputNode
        let natural = node.outputFormat(forBus: 0)
        guard natural.sampleRate > 0, natural.channelCount > 0,
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [transcriber], considering: natural),
            let converter = AVAudioConverter(from: natural, to: format)
        else {
            if arm.isCurrent { disarm(message: MonitorVoiceCopy.noInput) }
            return
        }
        try Task.checkCancellation()
        stage = .recognizer
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        defer { Task { await analyzer.cancelAndFinishNow() } }
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()
        let (input, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingOldest(32))
        defer { continuation.finish() }
        try await analyzer.start(inputSequence: input)
        try Task.checkCancellation()
        stage = .microphone
        guard node.outputFormat(forBus: 0) == natural else {
            disarm(message: MonitorVoiceCopy.inputChanged)
            return
        }
        // Left alone, the recognizer answers about once a second and closes a phrase about two
        // seconds after its end. Closing it at the pause gives the words right away.
        let microphone = MonitorVoiceMicrophoneInput(converter: converter, output: format, continuation: continuation,
            speechEnded: { Task { try? await analyzer.finalize(through: nil) } }) {
            guard arm.isCurrent else { return }
            arm.revoke()
            Task { @MainActor [weak self] in
                guard self?.lifetime === arm else { return }
                self?.disarm(message: MonitorVoiceCopy.interrupted)
            }
        }
        // AVAudioEngine invokes this on its audio thread. Prevent the callback from inheriting
        // the monitor's main actor and trapping on its first buffer.
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { @Sendable buffer, _ in
            microphone.append(buffer)
        }
        stopInput = {
            node.removeTap(onBus: 0)
            engine.stop()
            continuation.finish()
        }
        engine.prepare()
        let start = ProcessInfo.processInfo.systemUptime
        try engine.start()
        try Task.checkCancellation()
        stage = .recognizer
        listening = true
        show(nil)

        gate = VoiceUtteranceGate(settle: Self.interimInterval)
        let clock = { @MainActor in ProcessInfo.processInfo.systemUptime - start }
        for try await result in transcriber.results {
            guard arm.isCurrent, !Task.isCancelled else { return }
            let text = String(result.text.characters), end = result.range.end.seconds
            gate.hear(text, start: result.range.start.seconds, end: end, isFinal: result.isFinal,
                speechEnded: microphone.heard(text, end: end, isFinal: result.isFinal), now: clock())
            if let phrase = gate.phrase { showHeard(phrase) }
            act(arm: arm, clock: clock, execute: execute)
        }
    }

    /// Interim results come about a second apart. When noise hides the pause, the next one tells
    /// whether the sentence went on.
    private static let interimInterval = 1.1
}

/// The audio engine calls its input tap serially and the converter belongs to that tap.
@available(iOS 26, *)
final class MonitorVoiceMicrophoneInput: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let pause = OSAllocatedUnfairLock(initialState: VoicePauseDetector())
    private let speechEnded: @Sendable () -> Void
    private let interrupted: @Sendable () -> Void

    init(converter: AVAudioConverter, output: AVAudioFormat,
        continuation: AsyncStream<AnalyzerInput>.Continuation, speechEnded: @escaping @Sendable () -> Void = {},
        interrupted: @escaping @Sendable () -> Void
    ) {
        self.converter = converter
        self.output = output
        self.continuation = continuation
        self.speechEnded = speechEnded
        self.interrupted = interrupted
    }

    /// Whether the operator had stopped talking by the end of these words.
    func heard(_ text: String, end: Double, isFinal: Bool) -> Bool {
        pause.withLock {
            $0.hear(text, isFinal: isFinal)
            return $0.speechEnded(by: end)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.format == converter.inputFormat else { interrupted(); return }
        guard buffer.frameLength > 0 else { return }
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * output.sampleRate / buffer.format.sampleRate))
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
        let supplied = OSAllocatedUnfairLock(initialState: false)
        var error: NSError?
        let result = converter.convert(to: converted, error: &error) { _, status in
            let alreadyDelivered = supplied.withLock { delivered in
                defer { delivered = true }
                return delivered
            }
            status.pointee = alreadyDelivered ? .noDataNow : .haveData
            return alreadyDelivered ? nil : buffer
        }
        guard result != .error else { interrupted(); return }
        guard converted.frameLength > 0 else { return }
        // Resampling can shift frames across tap buffers. The analyzer advances its timeline
        // by each converted buffer's actual duration.
        let yielded = continuation.yield(AnalyzerInput(buffer: converted))
        if case .dropped = yielded { interrupted() }
        if pauseBegan(in: buffer) { speechEnded() }
    }

    /// Reads the level in 20 ms steps: a tap buffer can hold a tenth of a second or more.
    private func pauseBegan(in buffer: AVAudioPCMBuffer) -> Bool {
        guard let samples = buffer.floatChannelData?.pointee else { return false }
        let frames = Int(buffer.frameLength), rate = buffer.format.sampleRate
        let step = max(1, Int(rate / 50))
        let levels = stride(from: 0, to: frames, by: step).map { first in
            let count = min(step, frames - first)
            let power = (first..<first + count).reduce(0.0) { $0 + Double(samples[$1] * samples[$1]) }
            return (level: (power / Double(count)).squareRoot(), duration: Double(count) / rate)
        }
        return pause.withLock { pause in
            levels.reduce(false) { pause.append(level: $1.level, duration: $1.duration) || $0 }
        }
    }
}

@MainActor
public struct MonitorVoiceTool {
    public let control: MonitorVoiceControl
    fileprivate let target: VoiceControlTarget?
    fileprivate let settingsOpen: Bool
    private let execute: MonitorVoiceControl.Execute

    /// Keep the eligible camera target while Settings covers the monitor. Command dispatch
    /// stays unavailable until Settings has closed and the microphone has resumed.
    public init(control: MonitorVoiceControl, target: VoiceControlTarget?, settingsOpen: Bool,
        execute: @escaping MonitorVoiceControl.Execute) {
        self.control = control
        self.target = target
        self.settingsOpen = settingsOpen
        self.execute = execute
    }

    public var isAvailable: Bool {
        MonitorVoiceControl.supported && (target != nil || control.armed)
    }

    /// While listening there is always something to read: what is heard, else what to say.
    public var note: MonitorVoiceNote? {
        control.note ?? (control.listening
            ? .hint(recording: target?.recording, allows: control.preferences.allows) : nil)
    }

    public var canToggle: Bool {
        !settingsOpen && (control.armed || (target != nil && control.preferences.hasEnabledAction))
    }

    public func toggle() {
        guard canToggle else { return }
        if let target { control.toggle(target: target, execute: execute) }
        else { control.disarm() }
    }

    package func pauseForSettings() { control.pauseForSettings() }

    fileprivate func resumeAfterSettings(visible: Bool) {
        let eligible = visible && canToggle && UIApplication.shared.applicationState == .active
        if control.session.takeResume(for: target, eligible: eligible) { toggle() }
    }
}

package struct MonitorVoiceLifecycle: ViewModifier {
    private let voice: MonitorVoiceTool?
    private let visible: Bool
    @Environment(\.scenePhase) private var scenePhase

    package init(_ voice: MonitorVoiceTool?, visible: Bool) {
        self.voice = voice
        self.visible = visible
    }

    package func body(content: Content) -> some View {
        if let voice {
            let control = voice.control
            content
                .onChange(of: voice.target) { _, target in
                    if !control.session.matches(target) { control.disarm() }
                }
                .onChange(of: voice.settingsOpen) { _, open in
                    if open { voice.pauseForSettings() }
                    else { voice.resumeAfterSettings(visible: visible && scenePhase == .active) }
                }
                .onChange(of: visible) { _, shown in
                    if !shown && !voice.settingsOpen { control.disarm() }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background || (phase == .inactive && (control.listening || control.session.paused)) {
                        control.disarm()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
                    .receive(on: DispatchQueue.main)) { notification in
                    let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    if type == AVAudioSession.InterruptionType.ended.rawValue {
                        let raw = notification.userInfo?[AVAudioSessionInterruptionOptionKey]
                        let options = AVAudioSession.InterruptionOptions(rawValue: raw as? UInt ?? 0)
                        if scenePhase == .active, options.contains(.shouldResume) {
                            try? control.monitorAudio.resumeShutter()
                        }
                    } else if control.armed || control.session.paused {
                        control.disarm()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
                    .receive(on: DispatchQueue.main)) { notification in
                    let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    if control.listening, reason != AVAudioSession.RouteChangeReason.categoryChange.rawValue {
                        control.disarm()
                    }
                }
                .onDisappear { control.disarm() }
        } else {
            content
        }
    }
}
#endif
