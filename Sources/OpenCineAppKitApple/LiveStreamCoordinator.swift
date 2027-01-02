#if canImport(VideoToolbox) && canImport(Network)
import AVFoundation
import Foundation
import MonitorPresentation
import Observation
import OpenCineApple
import OpenCineCore
import OpenCineStreaming
import OpenCineStreamingApple

/// What an app gives live streaming: host values only, never a camera or a brand.
public struct LiveStreamHost {
    /// The keychain service for stream keys and entered servers, such as `<bundle id>.live-stream`.
    public var keychainService: String
    /// Where the selected service and the monitor switch are remembered.
    public var defaults: UserDefaults
    /// How the device reaches the camera now, from the app's existing connection mode; `nil`
    /// without a camera. Decides whether going live is allowed.
    public var route: @MainActor () -> StreamConnectionRoute?
    /// What the selected camera's feed delivers now; `nil` before a picture arrives.
    public var source: @MainActor () -> StreamSourceFormat?
    /// Stable camera or input identity for hosts that can switch between same-format sources.
    public var sourceID: @MainActor () -> String? = { nil }
    /// Sets (or, with `nil`, removes) the clean picture tap on the app's live picture runtime.
    public var attachPicture: @MainActor (MonitorCleanPictureTap?) -> Void
    /// The app's own microphone permission path, asked once the operator confirms Go live; `true`
    /// when the stream may use the microphone. Shared code never raises the system prompt itself.
    /// `LiveStreamHost.systemMicrophoneAccess` is the plain system request for an app with no
    /// gate of its own.
    public var microphoneAccess: @MainActor () async -> Bool
    /// A camera that can publish its own stream to this device ("1080p from camera"); `nil` for
    /// an app or camera without one.
    public var camera: (any LiveStreamCameraSource)?

    public init(
        keychainService: String, defaults: UserDefaults = .standard,
        route: @escaping @MainActor () -> StreamConnectionRoute?,
        source: @escaping @MainActor () -> StreamSourceFormat?,
        attachPicture: @escaping @MainActor (MonitorCleanPictureTap?) -> Void,
        microphoneAccess: @escaping @MainActor () async -> Bool,
        camera: (any LiveStreamCameraSource)? = nil
    ) {
        self.keychainService = keychainService
        self.defaults = defaults
        self.route = route
        self.source = source
        self.attachPicture = attachPicture
        self.microphoneAccess = microphoneAccess
        self.camera = camera
    }

    /// The system microphone request (asked once; later calls return the saved answer).
    @MainActor public static func systemMicrophoneAccess() async -> Bool {
        #if os(iOS)
            await StreamMicrophone.requestPermission()
        #else
            false
        #endif
    }
}

/// The key store as the coordinator uses it (`StreamKeyStore` in production).
protocol LiveStreamKeyStoring: Sendable {
    func key(for presetID: String) -> StreamKeyStore.Lookup
    func server(for presetID: String) -> StreamKeyStore.Lookup
    func save(key: String, server: String?, for presetID: String) -> Bool
    func remove(for presetID: String) -> Bool
}

extension StreamKeyStore: LiveStreamKeyStoring {}

/// One running stream as the coordinator drives it (`StreamPublisher` in production).
protocol LiveStreamPublishing: AnyObject, Sendable {
    func onStatus(_ handler: @escaping @Sendable (StreamRun.Status) -> Void)
    func start()
    func stop()
    func submitVideo(_ buffer: CVPixelBuffer)
    func submitAudio(_ buffer: AVAudioPCMBuffer)
}

extension StreamPublisher: LiveStreamPublishing {}

/// The stream's sound (the device microphone in production).
@MainActor protocol LiveStreamAudioCapture: AnyObject {
    func start(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws
    func stop()
}

/// Live streaming for one app: the settings card's values and actions, going live and stopping,
/// the status the monitor shows, and the lifecycle rules. Streaming is a passenger: it reads the
/// host's route and source and attaches a picture tap, and never sends a camera command or touches
/// the monitor, so a stream failure stays inside the stream.
@available(macOS 14.0, *)
@MainActor @Observable public final class LiveStreamCoordinator {
    @ObservationIgnored private let host: LiveStreamHost
    @ObservationIgnored private let keys: any LiveStreamKeyStoring
    @ObservationIgnored private let audio: (any LiveStreamAudioCapture)?
    @ObservationIgnored private let makePublisher:
        (StreamDestination, StreamOutputFormat, StreamPictureFitter.Mode) -> any LiveStreamPublishing
    @ObservationIgnored private let now: @Sendable () -> MonotonicInstant
    @ObservationIgnored private let makeCameraRelay: () -> any LiveStreamCameraRelaying
    @ObservationIgnored private let sleep: (Duration) async -> Void

    private var selectedID: String
    /// The operator's remembered Quality choice; it applies only while offered for the source.
    private var rememberedQuality: StreamQualityChoice
    private var serverDraft = ""
    private var keyState: LiveStreamKeyState = .absent
    private var problem: LiveStreamProblem?
    private var showOnMonitor: Bool
    private var session = LiveStreamSession.idle
    private var phase: LiveStreamPhase { session.phase }
    private var status: LiveStreamStatusState? { session.status }
    private var end: LiveStreamEnd? {
        guard case .ended(let reason) = phase else { return nil }
        return reason
    }
    private var cameraRun: CameraRun? { session.run?.camera }
    private var hot = false
    private var lowBattery = false
    /// Only one return can be outstanding. A successor camera run waits for it before acquiring.
    private var cameraReturn: Task<Void, Never>?

    @ObservationIgnored private var settingsRevision: UInt64 = 0
    @ObservationIgnored private var confirmationID = UUID()
    @ObservationIgnored private var foreground = true
    /// Monitor overlays on screen now; with none, a running stream shows the app-level pill.
    private(set) var monitorControlsOnScreen = 0

    private static let presets = StreamServicePreset.all + [.custom]
    private static let serviceKey = "opencine.livestream.service"
    private static let monitorKey = "opencine.livestream.showOnMonitor"
    private static let qualityKey = "opencine.livestream.quality"
    /// The output before a camera states its feed: the spec's wireless default.
    private static let fallbackSource = StreamSourceFormat(width: 1280, height: 720, frameRate: Rational(30, 1))

    public convenience init(host: LiveStreamHost) {
        #if os(iOS)
            let audio: (any LiveStreamAudioCapture)? = MicrophoneCapture()
        #else
            let audio: (any LiveStreamAudioCapture)? = nil
        #endif
        self.init(
            host: host, keys: StreamKeyStore(service: host.keychainService), audio: audio,
            makePublisher: { StreamPublisher(destination: $0, format: $1, fitting: $2) },
            now: { MonotonicInstant.now() })
    }

    init(
        host: LiveStreamHost, keys: any LiveStreamKeyStoring, audio: (any LiveStreamAudioCapture)?,
        makePublisher: @escaping (StreamDestination, StreamOutputFormat, StreamPictureFitter.Mode) -> any LiveStreamPublishing,
        makeCameraRelay: @escaping () -> any LiveStreamCameraRelaying = { CameraStreamRelayAdapter() },
        sleep: @escaping (Duration) async -> Void = liveStreamPause,
        now: @escaping @Sendable () -> MonotonicInstant
    ) {
        self.host = host
        self.keys = keys
        self.audio = audio
        self.makePublisher = makePublisher
        self.makeCameraRelay = makeCameraRelay
        self.sleep = sleep
        self.now = now
        let saved = host.defaults.string(forKey: Self.serviceKey)
        selectedID = Self.presets.contains { $0.id == saved } ? saved ?? "" : Self.presets[0].id
        showOnMonitor = host.defaults.object(forKey: Self.monitorKey) as? Bool ?? true
        rememberedQuality = host.defaults.string(forKey: Self.qualityKey).flatMap(StreamQualityChoice.init) ?? .cameraFeed
        reloadKey()
    }

    // MARK: Values

    private var preset: StreamServicePreset { Self.presets.first { $0.id == selectedID } ?? Self.presets[0] }

    public var isRunning: Bool { phase.isRunning }

    private var eligibility: LiveStreamEligibility {
        // The camera publishes over a shared network of its own, so its route does not matter.
        if effectiveQuality == .camera1080p { return .allowed }
        return switch host.route() {
        case .cameraWiFi: .cameraWiFi
        case nil: .noCamera
        case .usbCable, .captureCard, .sharedWiFi, .deviceHotspot: .allowed
        }
    }

    /// The choices offered for the current source, and the camera's own stream when it has one.
    private var offeredQualities: [StreamQualityChoice] {
        StreamQualityChoice.offered(for: host.source()) + (cameraPublishing == nil ? [] : [.camera1080p])
    }

    private var cameraPublishing: CameraStreamPublishing? { host.camera?.publishing }

    /// The camera's saved shared networks, this device's hotspot first.
    private var cameraNetworks: [LiveStreamNetwork] {
        let networks = host.camera?.networks ?? []
        return networks.filter(\.isHotspot) + networks.filter { !$0.isHotspot }
    }

    /// The remembered choice while it is offered (and usable), else the camera feed.
    private var effectiveQuality: StreamQualityChoice {
        if let run = session.run { return run.intent.choice }
        guard offeredQualities.contains(rememberedQuality) else { return .cameraFeed }
        if rememberedQuality == .camera1080p, cameraNetworks.isEmpty { return .cameraFeed }
        return rememberedQuality
    }

    /// The camera's own picture as a source: its size at the frame rate nearest the feed's.
    private func cameraSource(_ publishing: CameraStreamPublishing) -> StreamSourceFormat {
        let rate = publishing.frameRate(near: host.source()?.frameRate.map { Int($0.doubleValue.rounded()) })
        return StreamSourceFormat(width: publishing.width, height: publishing.height, frameRate: Rational(rate, 1))
    }

    private var format: StreamOutputFormat? {
        if let run = session.run { return run.format }
        let choice = effectiveQuality
        if choice == .camera1080p, let publishing = cameraPublishing {
            return StreamOutputFormat.resolve(selected: cameraSource(publishing), connected: [], preset: preset, choice: choice)
        }
        guard let source = host.source() else { return nil }
        return StreamOutputFormat.resolve(selected: source, connected: [], preset: preset, choice: choice)
    }

    private var quality: LiveStreamQuality? {
        let kind: LiveStreamQualityKind = switch effectiveQuality {
        case .cameraFeed: .source
        case .upscaled1080p: .upscaled
        case .camera1080p: .camera
        }
        return format.map {
            LiveStreamQuality(width: $0.width, height: $0.height, framesPerSecond: $0.frameRate.doubleValue,
                videoBitrateBps: $0.videoBitrateBps, kind: kind)
        }
    }

    private var qualityOptions: [LiveStreamQualityOption] {
        offeredQualities.map { choice in
            switch choice {
            case .cameraFeed: LiveStreamQualityOption(id: choice.rawValue, title: LiveStreamCopy.qualityCameraFeed)
            case .upscaled1080p:
                LiveStreamQualityOption(id: choice.rawValue, title: LiveStreamCopy.qualityUpscaled,
                    detail: LiveStreamCopy.qualityUpscaledDetail)
            case .camera1080p:
                LiveStreamQualityOption(id: choice.rawValue, title: LiveStreamCopy.qualityCamera,
                    detail: LiveStreamCopy.qualityCameraDetail,
                    unavailableReason: cameraNetworks.isEmpty ? LiveStreamCopy.qualityCameraNeedsNetwork : nil)
            }
        }
    }

    /// Whether the saved (or entered) server is encrypted; a fixed preset server always is.
    private var encrypted: Bool {
        if let run = session.run { return run.intent.destination.isEncrypted }
        return !(preset.allowsPlainRTMP
            && serverDraft.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("rtmp://"))
    }

    public var settingsState: LiveStreamSettingsState {
        LiveStreamSettingsState(
            services: Self.presets.map {
                LiveStreamServiceOption(id: $0.id, name: $0.displayName, keyHint: $0.keyHint,
                    needsServer: $0.requiresServerEntry, acceptsPlainServer: $0.allowsPlainRTMP,
                    vertical: $0.aspect == .portrait9x16)
            },
            selectedID: selectedID, server: serverDraft, key: keyState, quality: quality,
            sourceHeight: host.source().map { min($0.width, $0.height) }, eligibility: eligibility,
            showOnMonitor: showOnMonitor, phase: phase, problem: problem, qualityOptions: qualityOptions,
            selectedQualityID: effectiveQuality.rawValue)
    }

    /// What the monitor shows, or `nil` when the Go live control is hidden (no saved key, or the
    /// operator turned it off) and nothing is running or to report.
    public var monitorState: LiveStreamMonitorState? {
        guard phase.isRunning || end != nil || (showOnMonitor && keyState == .saved) else { return nil }
        return LiveStreamMonitorState(
            control: LiveStreamControlState(phase: phase, eligibility: eligibility, serviceName: preset.displayName,
                elapsedSeconds: status?.elapsedSeconds ?? 0),
            serviceName: preset.displayName, quality: quality, encrypted: encrypted, status: status, end: end,
            warning: phase.isRunning ? (hot ? .hot : lowBattery ? .lowBattery : nil) : nil,
            cameraStatus: cameraRun?.status, networkChoices: networkChoices)
    }

    /// Start buttons per shared network, when the camera's own stream could use more than one.
    private var networkChoices: [LiveStreamNetworkChoice] {
        guard !phase.isRunning, effectiveQuality == .camera1080p else { return [] }
        let networks = cameraNetworks
        return networks.count < 2 ? [] : networks.map { LiveStreamNetworkChoice(id: $0.id, name: $0.name) }
    }

    /// The camera's own stream is running or being started: the app hands the camera to the
    /// stream (no monitoring, no camera controls) until `LiveStreamCameraSource.finished()`.
    public var cameraStreamActive: Bool { cameraRun != nil || cameraReturn != nil }

    /// The relayed picture for the app's full-screen camera monitor while the camera streams.
    public var cameraDisplay: LiveStreamCameraDisplay? { cameraRun?.feed.display }

    /// The app-level pill: a running stream with no monitor showing its control, so the operator
    /// can always see and stop it.
    public var pillState: LiveStreamPillState? {
        guard phase.isRunning, monitorControlsOnScreen == 0 else { return nil }
        return LiveStreamPillState(phase: phase, serviceName: preset.displayName,
            elapsedSeconds: status?.elapsedSeconds ?? 0)
    }

    /// A monitor overlay came on screen (`LiveStreamMonitorOverlay` reports this itself).
    public func monitorControlsAppeared() { monitorControlsOnScreen += 1 }

    public func monitorControlsDisappeared() { monitorControlsOnScreen = max(0, monitorControlsOnScreen - 1) }

    // MARK: Settings actions

    public func selectService(_ id: String) {
        guard !phase.isRunning, Self.presets.contains(where: { $0.id == id }) else { return }
        if selectedID != id { settingsChanged() }
        selectedID = id
        host.defaults.set(id, forKey: Self.serviceKey)
        problem = nil
        reloadKey()
    }

    public func setServer(_ text: String) {
        guard !phase.isRunning, keyState != .saved else { return }
        if serverDraft != text { settingsChanged() }
        serverDraft = text
        problem = nil
    }

    /// Validates the pasted key with the entered server and the service's scheme rule, then stores
    /// both. A refusal is shown as a problem and nothing is stored.
    public func saveKey(_ pasted: String) {
        guard !phase.isRunning else { return }
        let server = preset.requiresServerEntry ? serverDraft.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        do {
            _ = try StreamDestination(preset: preset, enteredServerURL: server, streamKey: pasted)
        } catch let error as StreamDestinationError {
            problem = Self.problem(error, plainAllowed: preset.allowsPlainRTMP)
            return
        } catch {
            problem = .invalidServer
            return
        }
        let key = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        settingsChanged()
        if keys.save(key: key, server: server, for: preset.id) {
            problem = nil
            keyState = .saved
            serverDraft = server ?? ""
        } else {
            reloadKey()
        }
    }

    public func removeKey() {
        guard !phase.isRunning else { return }
        settingsChanged()
        _ = keys.remove(for: preset.id)
        reloadKey()
    }

    /// Chooses a Quality option by its id; remembered for the next stream. Ignored while a stream
    /// runs or for an unknown id.
    public func selectQuality(_ id: String) {
        guard !phase.isRunning, let choice = StreamQualityChoice(rawValue: id) else { return }
        if choice != rememberedQuality { settingsChanged() }
        rememberedQuality = choice
        host.defaults.set(id, forKey: Self.qualityKey)
    }

    public func setShowOnMonitor(_ value: Bool) {
        showOnMonitor = value
        host.defaults.set(value, forKey: Self.monitorKey)
    }

    // MARK: Going live

    private func settingsChanged() {
        settingsRevision &+= 1
        if end == .background { dismissNotice() }
    }

    /// The alert holds this single-use decision. A later render cannot retarget its buttons.
    func captureStart() -> @MainActor (String?) -> Void {
        confirmationID = UUID()
        let id = confirmationID
        let choices = effectiveQuality == .camera1080p ? cameraNetworks : []
        let requests = choices.isEmpty ? [intent(networkID: nil)].compactMap { $0 }
            : choices.compactMap { intent(networkID: $0.id) }
        return { [weak self] networkID in
            guard let self, self.confirmationID == id else { return }
            self.confirmationID = UUID()
            let request = networkID == nil && requests.count == 1
                ? requests.first : requests.first { $0.network?.id == networkID }
            if let request { self.schedule(request) }
        }
    }

    public func start() { captureStart()(nil) }
    public func start(network id: String) { captureStart()(id) }

    public func restart() {
        guard foreground, case .interrupted(let confirmed) = session else { return }
        schedule(confirmed)
    }

    public func stop() { finish(.stopped, stopPublisher: true) }

    /// Asks the camera to start its stream again (after it was lost or stopped answering); the
    /// outgoing stream stays up meanwhile.
    public func retryCamera() {
        guard let cameraRun, cameraRun.status.offersRetry else { return }
        cameraRun.status = .recovering
        cameraRun.task = Task { await runCamera(cameraRun, attempts: 1) }
    }

    /// The app is about to quit: end the camera's stream (bounded by the camera source) so the
    /// camera does not stay live with nothing to receive it.
    public func prepareForTermination() async {
        foreground = false
        stop()
        await cameraStreamEnded()
    }

    /// Returns once the camera's stream has been ended and the camera handed back (at once when
    /// none is ending), so a background task can cover the camera's end command.
    public func cameraStreamEnded() async { await cameraReturn?.value }

    public func dismissNotice() {
        guard !isRunning else { return }
        session = .idle
    }

    /// The app left the screen: streaming is foreground only, so the stream ends now and a notice
    /// offers one tap restart on return.
    public func sceneDidEnterBackground() {
        foreground = false
        confirmationID = UUID()
        finish(.background, stopPublisher: true)
    }

    public func sceneDidBecomeActive() {
        foreground = true
        if case .interrupted(let confirmed) = session, intent(networkID: confirmed.network?.id) != confirmed {
            dismissNotice()
        }
    }

    /// Warn on heat or a low battery while live; never stop for them.
    public func updateDeviceConditions(hot: Bool, lowBattery: Bool) {
        self.hot = hot
        self.lowBattery = lowBattery
    }

    private func intent(networkID: String?) -> StreamIntent? {
        guard foreground, eligibility.allowsGoLive else { return nil }
        let choice = effectiveQuality
        let network = cameraNetworks.first { $0.id == networkID }
        guard (choice == .camera1080p && network != nil) || (choice != .camera1080p && networkID == nil)
        else { return nil }
        guard let destination = currentDestination() else { return nil }
        return StreamIntent(service: selectedID, revision: settingsRevision, destination: destination,
            route: host.route(), sourceID: host.sourceID(), source: host.source(), choice: choice,
            publishing: choice == .camera1080p ? cameraPublishing : nil, network: network)
    }

    private func currentDestination() -> StreamDestination? {
        guard case .stored(let key) = keys.key(for: preset.id) else {
            reloadKey()
            return nil
        }
        let server = preset.requiresServerEntry ? keys.server(for: preset.id).value : nil
        do {
            return try StreamDestination(preset: preset, enteredServerURL: server, streamKey: key)
        } catch let error as StreamDestinationError {
            problem = Self.problem(error, plainAllowed: preset.allowsPlainRTMP)
        } catch {}
        return nil
    }

    /// Reserve the start before the first task hop, including the permission prompt.
    private func schedule(_ request: StreamIntent) {
        guard foreground, !isRunning else { return }
        dismissNotice()
        guard intent(networkID: request.network?.id) == request else { return }
        let task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.prepare(request)
        }
        session = request.network == nil && audio != nil
            ? .authorizing(request, task) : .preparing(request, task)
    }

    func begin(networkID: String? = nil) async {
        captureStart()(networkID)
        await session.preparation?.value
    }

    private func prepare(_ request: StreamIntent) async {
        let permitted: Bool
        if request.network != nil {
            await cameraStreamEnded()
            permitted = true
        } else {
            permitted = audio == nil ? true : await host.microphoneAccess()
        }
        guard !Task.isCancelled, session.preparation != nil else { return }
        guard intent(networkID: request.network?.id) == request else {
            return finish(.stopped, stopPublisher: false)
        }
        guard permitted else { return finish(.microphoneDenied, stopPublisher: false) }

        let source: StreamSourceFormat
        let input: LiveStreamRun.Input
        if let network = request.network {
            guard let publishing = request.publishing, let camera = host.camera else {
                return finish(.stopped, stopPublisher: false)
            }
            source = cameraSource(publishing)
            input = .camera(CameraRun(camera: camera, network: network,
                frameRate: source.frameRate.map { Int($0.doubleValue.rounded()) } ?? 30))
        } else {
            source = request.source ?? Self.fallbackSource
            input = .monitor(host, audio)
        }
        let format = StreamOutputFormat.resolve(selected: source, connected: [], preset: preset, choice: request.choice)
        let run = LiveStreamRun(intent: request, format: format, input: input)
        session = .connecting(run)
        if let camera = run.camera {
            camera.task = Task { await runCamera(camera, attempts: 2) }
        } else {
            startPublisher(run)
        }
    }

    private func startPublisher(_ run: LiveStreamRun) {
        guard session.run === run else { return }
        if run.relay != nil {
            run.resumeCamera()
            return
        }
        let publisher = makePublisher(run.intent.destination, run.format, preset.aspect == .portrait9x16 ? .centerCrop : .fit)
        guard session.run === run else { return publisher.stop() }
        run.start(publisher, relay: observe(publisher))
    }

    private func observe(_ publisher: any LiveStreamPublishing) -> StatusRelay {
        let relay = StatusRelay(now: now)
        relay.deliver = { [weak self, weak relay] status, instant in
            DispatchQueue.main.async { [weak self, weak relay] in
                guard let relay else { return }
                self?.relayed(status, at: instant, from: relay)
            }
        }
        publisher.onStatus { [weak relay] in relay?.offer($0) }
        return relay
    }

    private func relayed(_ status: StreamRun.Status, at instant: MonotonicInstant, from relay: StatusRelay) {
        guard session.run?.relay === relay else { return }
        receive(status, at: instant)
    }

    /// One status from the running stream.
    func receive(_ run: StreamRun.Status, at instant: MonotonicInstant) {
        guard let current = session.run, current.relay != nil else { return }
        let phase: LiveStreamPhase
        switch run.phase {
        case .connecting: phase = .connecting
        case .live: phase = .live
        case .reconnecting(let attempt):
            // A first connection that fails ends at once; only a stream that went live retries.
            guard run.liveSince != nil else { return finish(.unreachable, stopPublisher: true) }
            phase = .reconnecting(attempt: attempt)
        case .ended(.stopped): return finish(.stopped, stopPublisher: false)
        case .ended(.refused(let reason)): return finish(.refused(reason: reason), stopPublisher: false)
        case .ended(.gaveUp): return finish(.gaveUp, stopPublisher: false)
        }
        let elapsed = run.liveSince.map { Int((instant - $0).components.seconds) } ?? 0
        let health: LiveStreamHealth = switch run.health {
        case .good: .good
        case .congested: .congested
        case .offline: .offline
        }
        session = .publishing(current, LiveStreamStatusState(phase: phase, elapsedSeconds: max(0, elapsed),
            sentBitrateBps: run.sentBitrateBps, droppedGroups: run.droppedVideoGroups, health: health))
    }

    private func finish(_ reason: LiveStreamEnd, stopPublisher: Bool) {
        confirmationID = UUID()
        let confirmed: StreamIntent
        let previous = session
        switch previous {
        case .authorizing(let intent, _), .preparing(let intent, _): confirmed = intent
        case .publishing(let run, _): confirmed = run.intent
        case .idle, .stopping, .interrupted, .ended: return
        }
        // Fence reentrant host callbacks and any queued status before releasing resources.
        session = .stopping(previous.phase)
        previous.preparation?.cancel()
        previous.run?.close(stopPublisher: stopPublisher)
        if let camera = previous.run?.camera {
            cameraReturn = Task { [weak self] in
                await camera.returnToHost()
                self?.cameraReturn = nil
            }
        }
        switch reason {
        case .stopped: session = .idle
        case .background: session = .interrupted(confirmed)
        default: session = .ended(reason)
        }
    }

    // MARK: 1080p from camera

    /// Attempts to get the camera's picture: a failed start pauses and tries again; a picture
    /// that went away is tried again at once (`attempts` counts the tries left).
    private func runCamera(_ run: CameraRun, attempts: Int) async {
        var left = attempts
        var lastError: LiveStreamCameraError?
        while left > 0 {
            left -= 1
            switch await attemptCamera(run) {
            case .cancelled:
                return
            case .lost:
                guard cameraRun === run else { return }
                run.status = .recovering
                left = 1
                lastError = nil
            case .failed(let error):
                guard cameraRun === run, !Task.isCancelled else { return }
                lastError = error ?? lastError
                if left > 0 {
                    await pause(.seconds(3))
                    if Task.isCancelled || cameraRun !== run { return }
                }
            }
        }
        guard cameraRun === run, !Task.isCancelled else { return }
        if session.run?.relay == nil {
            finish(lastError == .notResponding ? .cameraNotResponding : .cameraDidNotStart, stopPublisher: false)
        } else {
            run.status = lastError == .notResponding ? .notResponding : .lost
        }
    }

    private enum CameraAttempt {
        case cancelled
        /// The picture arrived and later went away.
        case lost
        case failed(LiveStreamCameraError?)
    }

    private enum CameraSignal {
        case relay(LiveStreamCameraRelayEvent)
        case timeout
        case stalled
    }

    /// Preparing the camera deliberately releases the monitor connection. Its route and feed
    /// can disappear, but an identified replacement, a changed key or a missing network ends consent.
    private func admitsCamera(_ run: CameraRun) -> Bool {
        guard !Task.isCancelled, foreground, cameraRun === run, let confirmed = session.run?.intent else { return false }
        let sourceID = host.sourceID()
        guard (sourceID == nil || sourceID == confirmed.sourceID),
            cameraNetworks.contains(run.network), currentDestination() == confirmed.destination
        else {
            finish(.stopped, stopPublisher: true)
            return false
        }
        return true
    }

    /// One try: open a receiver under a fresh key, ask the camera to publish to it, and wait for its
    /// first picture (60 s at most). The first picture of the stream starts the outgoing publish.
    private func attemptCamera(_ run: CameraRun) async -> CameraAttempt {
        guard admitsCamera(run) else { return .cancelled }
        let address: String
        do {
            address = try await run.camera.prepare(run.network)
        } catch {
            return Task.isCancelled ? .cancelled : .failed(error as? LiveStreamCameraError)
        }
        guard admitsCamera(run) else { return .cancelled }
        let (signals, continuation) = AsyncStream<CameraSignal>.makeStream()
        defer { continuation.finish() }
        let token = StreamReceiverToken.random()
        let relay = makeCameraRelay()
        let feed = run.feed
        let attempt = run.open(relay)
        let now = now
        relay.open(token: token, video: { feed.video($0, attempt: attempt, at: now()) },
            audio: { feed.audio($0, attempt: attempt) },
            events: { continuation.yield(.relay($0)) })
        do {
            try await run.camera.startPublishing(
                to: token.publishURL(host: address), network: run.network, frameRate: run.frameRate)
        } catch {
            if Task.isCancelled { return .cancelled }
            await run.endAttempt()
            return .failed(error as? LiveStreamCameraError)
        }
        guard admitsCamera(run) else { return .cancelled }
        let sleep = sleep
        let timer = Task {
            await sleep(.seconds(60))
            if !Task.isCancelled { continuation.yield(.timeout) }
        }
        var watchdog: Task<Void, Never>?
        defer {
            watchdog?.cancel()
            timer.cancel()
        }
        var pictured = false
        for await signal in signals {
            guard cameraRun === run else { return .cancelled }
            switch signal {
            case .relay(.connected):
                continue
            case .relay(.firstPicture):
                guard !pictured else { continue }
                guard admitsCamera(run) else { return .cancelled }
                timer.cancel()
                pictured = true
                // The socket may remain open after the last decodable picture.
                let first = now()
                watchdog = Task {
                    let limit = Duration.seconds(5)
                    var remaining = limit
                    while !Task.isCancelled {
                        await sleep(remaining)
                        guard !Task.isCancelled else { return }
                        remaining = limit - (now() - (feed.lastPicture ?? first))
                        if remaining <= .zero {
                            continuation.yield(.stalled)
                            return
                        }
                    }
                }
                if let current = session.run { startPublisher(current) }
                run.status = .live
            case .timeout:
                if pictured { continue }
                await run.endAttempt()
                return .failed(nil)
            case .stalled, .relay(.lost), .relay(.listenFailed):
                await run.endAttempt()
                return pictured ? .lost : .failed(nil)
            }
        }
        return .cancelled
    }

    /// Waits `duration` unless the task is cancelled first.
    private func pause(_ duration: Duration) async {
        let (done, continuation) = AsyncStream<Void>.makeStream()
        let sleep = sleep
        let timer = Task {
            await sleep(duration)
            continuation.yield()
        }
        defer {
            timer.cancel()
            continuation.finish()
        }
        for await _ in done { break }
    }

    private func reloadKey() {
        switch keys.key(for: preset.id) {
        case .stored: keyState = .saved
        case .absent: keyState = .absent
        case .unavailable: keyState = .unavailable
        }
        serverDraft = preset.requiresServerEntry ? keys.server(for: preset.id).value ?? "" : ""
    }

    private static func problem(_ error: StreamDestinationError, plainAllowed: Bool) -> LiveStreamProblem {
        switch error {
        case .notRTMPS: .notRTMPS(plainAllowed: plainAllowed)
        case .invalidServerURL: .invalidServer
        case .emptyKey: .emptyKey
        case .keyLooksLikeURL: .keyLooksLikeURL
        }
    }
}

/// The coordinator's real pause (a named function: async closure literals as default arguments
/// trip swiftlang/swift#92017).
func liveStreamPause(_ duration: Duration) async { try? await Task.sleep(for: duration) }

/// One "1080p from camera" stream from Go live until the camera is returned.
@available(macOS 14.0, *)
@MainActor @Observable final class CameraRun {
    let camera: any LiveStreamCameraSource
    let network: LiveStreamNetwork
    let frameRate: Int
    let feed = CameraFeed()
    var status = LiveStreamCameraStatus.starting
    @ObservationIgnored var task: Task<Void, Never>?

    private enum Attempt {
        case idle
        case receiving(any LiveStreamCameraRelaying)
        case awaitingEnd
    }
    @ObservationIgnored private var attempt = Attempt.idle

    init(camera: any LiveStreamCameraSource, network: LiveStreamNetwork, frameRate: Int) {
        self.camera = camera
        self.network = network
        self.frameRate = frameRate
    }

    func open(_ relay: any LiveStreamCameraRelaying) -> UUID {
        attempt = .receiving(relay)
        return feed.beginAttempt()
    }

    private func closeReceiver() {
        guard case .receiving(let relay) = attempt else { return }
        attempt = .awaitingEnd
        feed.retireAttempt()
        relay.close()
    }

    func endAttempt() async {
        closeReceiver()
        guard case .awaitingEnd = attempt else { return }
        // Stop may cancel the camera loop during this wait. The end itself must complete.
        attempt = .idle
        await Task { await camera.endPublishing() }.value
    }

    func cancel() {
        task?.cancel()
        closeReceiver()
    }

    func returnToHost() async {
        await task?.value
        await endAttempt()
        camera.finished()
    }
}

/// Where the camera's decoded pictures and sound go, from the receiver's threads: the outgoing
/// publisher (once the first picture started it) and the monitor's display.
final class CameraFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var publisher: (any LiveStreamPublishing)?
    let display = LiveStreamCameraDisplay()

    /// Each attempt must pass the first-picture consent check, including a reconnect.
    func publish(to publisher: any LiveStreamPublishing) {
        lock.withLock {
            if attempt != nil { self.publisher = publisher }
        }
    }

    private var attempt: UUID?
    private var pictureAt: MonotonicInstant?
    var lastPicture: MonotonicInstant? { lock.withLock { pictureAt } }

    func beginAttempt() -> UUID {
        let id = UUID()
        lock.withLock {
            attempt = id
            pictureAt = nil
        }
        return id
    }

    func retireAttempt() {
        lock.withLock {
            attempt = nil
            publisher = nil
        }
    }

    func video(_ buffer: CVPixelBuffer, attempt id: UUID, at instant: MonotonicInstant) {
        lock.withLock {
            guard id == attempt else { return }
            pictureAt = instant
            publisher?.submitVideo(buffer)
            display.show(buffer)
        }
    }

    func audio(_ buffer: AVAudioPCMBuffer, attempt id: UUID) {
        lock.withLock {
            guard id == attempt else { return }
            publisher?.submitAudio(buffer)
        }
    }
}

/// Carries status from the publisher's queue to the main actor at most twice a second, except that
/// a change of phase or health always goes at once.
final class StatusRelay: @unchecked Sendable {
    private let lock = NSLock()
    private let now: @Sendable () -> MonotonicInstant
    // Guarded by `lock`.
    private var last: (status: StreamRun.Status, at: MonotonicInstant)?
    private var cancelled = false
    /// Set once before the publisher starts.
    var deliver: (@Sendable (StreamRun.Status, MonotonicInstant) -> Void)?

    init(now: @escaping @Sendable () -> MonotonicInstant) { self.now = now }

    func offer(_ status: StreamRun.Status) {
        let instant = now()
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        if let last, last.status.phase == status.phase, last.status.health == status.health,
            instant - last.at < .milliseconds(500)
        {
            lock.unlock()
            return
        }
        last = (status, instant)
        let callback = deliver
        lock.unlock()
        callback?(status, instant)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        deliver = nil
        last = nil
        lock.unlock()
    }
}

#if os(iOS)
    /// The device microphone behind the coordinator's audio seam.
    @MainActor final class MicrophoneCapture: LiveStreamAudioCapture {
        private let microphone = StreamMicrophone()
        func start(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
            try microphone.start(onBuffer: onBuffer)
        }
        func stop() { microphone.stop() }
    }
#endif
#endif
