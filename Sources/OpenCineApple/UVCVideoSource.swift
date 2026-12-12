#if os(iOS) && canImport(AVFoundation)
    import AVFoundation
    import Foundation
    import OpenCineCore
    import UIKit
    import os

    /// What the HDMI capture path is currently doing. Operator copy for each state stays in the app.
    public enum UVCVideoSourceState: Equatable, Sendable {
        /// This device cannot host a capture device at all. iPadOS exposes UVC devices; iOS does not.
        case unsupportedDevice
        /// The operator has not granted camera access, or refused it.
        case permissionDenied
        /// Supported and permitted, but nothing is plugged in.
        case waitingForDevice
        /// A device is attached and the session is coming up, or is coming back after the
        /// picture stopped (the camera's HDMI dropped, the session failed or was interrupted).
        case starting
        /// Frames are arriving: published on the first frame of each session, so a device with no
        /// signal behind it reads as `starting`. Carries the device's own product name and the
        /// format actually selected: the resolution and rate are the first thing to check when the
        /// picture looks worse than expected, and they should not need a console to read.
        case streaming(deviceName: String, format: String?)
        case failed(reason: String)

        public var isStreaming: Bool {
            if case .streaming = self { return true }
            return false
        }
    }

    /// A native capture source: an HDMI signal digitised by an attached USB Video Class device
    /// (plan 3.2: capture devices participate without a manufacturer package).
    ///
    /// ## Why this is native rather than a USB driver
    ///
    /// `AVCaptureDevice.DeviceType.external` *is* UVC on iPadOS ("On iPad, external devices are those
    /// that conform to the UVC specification", `AVCaptureDevice.h`), available from iOS 17. No
    /// entitlement is required; only visionOS before 3.0 needed one. So the whole capture path is
    /// AVFoundation, and the dongle's vendor and chipset never matter.
    ///
    /// ## Frames
    ///
    /// Each captured `CVPixelBuffer` is lent to the consumer as a `DecodedFrameLease` stamped with
    /// this source's stream and generation. Frames stay YCbCr, in the device's own layout where the
    /// output can deliver it, carrying the YCbCr matrix `CaptureFrameColorimetry` decided and no
    /// transfer or primaries attachment; a consumer renders them with `LiveFrameDecoding`, which
    /// also ignores the colour space the capture IOSurface carries, so they decode to the signal's
    /// own code values. Asking AVFoundation for BGRA let it pick the matrix, and it decoded an
    /// untagged or class-default tagged HD signal as BT.601 (saturated colours thrown toward
    /// green). The generation advances
    /// whenever the capture device goes away or changes, so a frame buffered from the previous
    /// device is stale.
    /// The source used to render every frame to a `UIImage` on the capture queue; that render (an
    /// app whose consumers need a CGImage-backed bitmap) is now the app's, done only for the frames
    /// the newest-wins stream actually hands over.
    ///
    /// ## Cadence and recovery
    ///
    /// The automatic format runs the camera's movie rate (`sourceFrameRate`) when the chosen
    /// resolution offers it (`UVCCaptureFormatPolicy`), and frames that repeat the previous
    /// picture are dropped before the stream (`CaptureFrameRepeatFilter`), so what reaches the
    /// consumer is the camera's own cadence. `UVCCaptureWatchdog` restarts the session when frames
    /// stop (the camera's HDMI dropped), when the session reports a runtime error, and when an
    /// interruption ends without the session resuming; meanwhile the state reads `starting`.
    public final class UVCVideoSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
        @unchecked Sendable
    {
        /// Whether this hardware can host a UVC capture device at all.
        ///
        /// iPad only, in every configuration, and deliberately checked by idiom rather than by
        /// probing for devices, so a connect flow can explain the limitation on an iPhone instead
        /// of showing a path that will never find anything. The Simulator reports `.pad` on an
        /// iPad simulator but never enumerates a device, which lands on `waitingForDevice`.
        @MainActor public static var isSupportedHardware: Bool { isDocumentedHardware }

        /// Whether Apple documents UVC support on this hardware. Kept separate from
        /// `isSupportedHardware` so a build that lets a phone try can still explain why it found
        /// nothing.
        @MainActor public static var isDocumentedHardware: Bool {
            #if targetEnvironment(macCatalyst)
                true
            #else
                UIDevice.current.userInterfaceIdiom == .pad
            #endif
        }

        /// Delivered frames, newest-wins.
        ///
        /// A stream rather than a callback so the consumer is a single serial loop instead of one
        /// task per frame, which at 60 fps would both churn tasks and let frames overtake each
        /// other on the way to the screen. `bufferingNewest(1)` is the monitor's rule stated as a
        /// policy: show the latest frame, drop what it replaced.
        public let frames: AsyncStream<DecodedFrameLease>
        /// Stamps `frames`; advances when the capture device goes away or changes.
        public let fence: DecodedFrameFence
        private let framesContinuation: AsyncStream<DecodedFrameLease>.Continuation
        /// Called on the main actor whenever `state` changes.
        private let onStateChange: @MainActor (UVCVideoSourceState) -> Void
        private let log: Logger

        private let session = AVCaptureSession()
        /// Serial queue owning session mutation and sample delivery. `startRunning` blocks, so it
        /// must never be the main thread.
        private let captureQueue: DispatchQueue
        private var currentDevice: AVCaptureDevice?
        private let selectedDeviceID: String?
        private let requestedMode: UVCCaptureMode?
        /// The camera's own movie rate, which the automatic pick runs when the device offers it.
        /// Capture queue only.
        private var sourceFrameRate: Double?
        private var deviceObservers: [NSObjectProtocol] = []
        /// Session error and interruption observers; removed on stop.
        private var sessionObservers: [NSObjectProtocol] = []
        /// Restarts a session whose frames stopped. Capture queue only.
        private var watchdog = UVCCaptureWatchdog()
        private var watchdogTimer: DispatchSourceTimer?
        /// Drops the repeats a device running faster than the camera sends. Capture queue only.
        private var repeatFilter = CaptureFrameRepeatFilter()
        /// What `.streaming` will say once the running session's first frame arrives.
        private var pendingStreamingState: UVCVideoSourceState?
        private var isRunning = false
        private let identityLock = NSLock()
        private var deviceIdentity: CaptureDeviceIdentity?

        /// The USB identity of the capture device frames currently come from, or nil before a
        /// device streams or when AVFoundation names no USB IDs for it. A consumer passes it to
        /// ``CaptureCalibration/forDevice(_:)``, which corrects every UVC capture device alike;
        /// the identity itself is diagnostic. It changes with the device, before that device's
        /// first frame; a frame from the device before it carries an older generation, which the
        /// fence already refuses.
        public var captureDeviceIdentity: CaptureDeviceIdentity? {
            identityLock.withLock { deviceIdentity }
        }

        /// A capture device's USB identity, from its model ID (`"UVC Camera VendorID_13407
        /// ProductID_8496"`) or, failing that, its unique ID.
        static func identity(modelID: String, uniqueID: String) -> CaptureDeviceIdentity? {
            CaptureDeviceIdentity(deviceIdentifier: modelID)
                ?? CaptureDeviceIdentity(deviceIdentifier: uniqueID)
        }

        private func setDeviceIdentity(_ identity: CaptureDeviceIdentity?) {
            identityLock.withLock { deviceIdentity = identity }
        }
        private var wantsCapture = false
        @MainActor private var stopped = false
        public struct Statistics: Equatable, Sendable {
            public var captured: UInt64 = 0
            public var captureDropped: UInt64 = 0
            public var consumerReplaced: UInt64 = 0
            /// Frames that repeated the previous picture and were not handed on.
            public var repeated: UInt64 = 0
            /// Sessions the watchdog restarted after the picture stopped.
            public var restarts: UInt64 = 0
        }
        private let counters = OSAllocatedUnfairLock(initialState: Statistics())
        public var statistics: Statistics { counters.withLock { $0 } }

        /// `queueLabel` and `logSubsystem` name the capture queue and log category after the app.
        /// `requestedMode` runs one mode and nothing else; without it the automatic pick runs, at
        /// `sourceFrameRate` (the camera's movie rate) when the chosen resolution offers it.
        public init(
            stream: StreamID = StreamID(), queueLabel: String, logSubsystem: String,
            selectedDeviceID: String? = nil, requestedMode: UVCCaptureMode? = nil,
            sourceFrameRate: Double? = nil,
            onStateChange: @escaping @MainActor (UVCVideoSourceState) -> Void
        ) {
            self.selectedDeviceID = selectedDeviceID
            self.requestedMode = requestedMode
            self.sourceFrameRate = sourceFrameRate
            (self.frames, self.framesContinuation) = AsyncStream.makeStream(
                of: DecodedFrameLease.self, bufferingPolicy: .bufferingNewest(1))
            self.fence = DecodedFrameFence(stream: stream)
            self.onStateChange = onStateChange
            self.log = Logger(subsystem: logSubsystem, category: "uvc-capture")
            self.captureQueue = DispatchQueue(label: queueLabel, qos: .userInitiated)
            super.init()
        }

        // MARK: - Lifecycle

        /// Requests permission if needed, then brings the session up around whatever is attached.
        @MainActor
        public func start() async {
            guard !stopped else { return }
            guard Self.isSupportedHardware else {
                onStateChange(.unsupportedDevice)
                return
            }
            guard await Self.ensureCameraAccess() else {
                onStateChange(.permissionDenied)
                return
            }
            guard !stopped else { return }
            observeDeviceChanges()
            observeSession()
            Self.logDiscoverableVideoDevices()
            onStateChange(.starting)
            captureQueue.async { [weak self] in
                self?.wantsCapture = true
                self?.startWatchdogTimer()
                self?.configureAndRun()
            }
        }

        /// Runs the automatic pick at the camera's movie rate from now on (nil: unknown). A change
        /// restarts a running automatic session in the new mode; a requested mode is left alone.
        public func setSourceFrameRate(_ rate: Double?) {
            captureQueue.async { [weak self] in
                guard let self, self.sourceFrameRate != rate else { return }
                self.sourceFrameRate = rate
                guard self.wantsCapture, self.requestedMode == nil, self.currentDevice != nil
                else { return }
                self.log.info("UVC camera rate \(rate ?? 0, privacy: .public): reconfiguring")
                self.restartSession()
            }
        }

        /// Debug-only census of every video device the system will admit to.
        ///
        /// The question is not really "does `.external` return something" but whether the dongle
        /// shows up *at all*, possibly under another type, the way Mac Catalyst reports external
        /// cameras as `builtInWideAngleCamera` unless an Info.plist key opts in. "Found nothing"
        /// and "found it, filed differently" are very different answers.
        private static func logDiscoverableVideoDevices() {
            #if DEBUG
                let types: [AVCaptureDevice.DeviceType] = [
                    .external, .builtInWideAngleCamera, .builtInTelephotoCamera,
                    .builtInUltraWideCamera, .builtInDualCamera, .builtInDualWideCamera,
                    .builtInTripleCamera, .continuityCamera,
                ]
                let devices = AVCaptureDevice.DiscoverySession(
                    deviceTypes: types, mediaType: .video, position: .unspecified
                ).devices
                let census =
                    devices
                    .map { "\($0.localizedName) [\($0.deviceType.rawValue)]" }
                    .joined(separator: ", ")
                print("UVC census (\(devices.count)): \(census.isEmpty ? "none" : census)")
            #endif
        }

        /// Tears the session down. Safe to call more than once, and safe to call before `start`.
        @MainActor
        public func stop() {
            stopped = true
            deviceObservers.forEach(NotificationCenter.default.removeObserver)
            deviceObservers.removeAll()
            sessionObservers.forEach(NotificationCenter.default.removeObserver)
            sessionObservers.removeAll()
            // Ends the consumer's `for await`, so a stopped source can never keep a loop alive.
            framesContinuation.finish()
            fence.advance()
            captureQueue.async { [weak self] in
                guard let self else { return }
                self.wantsCapture = false
                self.watchdogTimer?.cancel()
                self.watchdogTimer = nil
                self.watchdog.stopped()
                if self.session.isRunning { self.session.stopRunning() }
                self.isRunning = false
                self.session.inputs.forEach(self.session.removeInput)
                self.session.outputs.forEach(self.session.removeOutput)
                self.currentDevice = nil
            }
        }

        private static func ensureCameraAccess() async -> Bool {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: return true
            case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
            default: return false
            }
        }

        /// A capture dongle is hot-pluggable and is very often plugged in *after* the operator has
        /// chosen HDMI, so attach/detach has to re-drive the session rather than being read once.
        @MainActor
        private func observeDeviceChanges() {
            let center = NotificationCenter.default
            deviceObservers.forEach(center.removeObserver)
            deviceObservers.removeAll()
            for name in [
                AVCaptureDevice.wasConnectedNotification,
                AVCaptureDevice.wasDisconnectedNotification,
            ] {
                let observer = center.addObserver(
                    forName: name, object: nil, queue: .main
                ) { [weak self] _ in
                    guard let self else { return }
                    self.captureQueue.async { self.configureAndRun() }
                }
                deviceObservers.append(observer)
            }
        }

        /// A session that fails or is interrupted does not come back by itself in every case, and
        /// a capture device whose HDMI signal drops often just stops delivering frames: the
        /// watchdog restarts the session in all three cases (S10-017, S14-006).
        @MainActor
        private func observeSession() {
            let center = NotificationCenter.default
            sessionObservers.forEach(center.removeObserver)
            sessionObservers.removeAll()
            let events: [(Notification.Name, SessionEvent)] = [
                (AVCaptureSession.runtimeErrorNotification, .runtimeError),
                (AVCaptureSession.wasInterruptedNotification, .interrupted),
                (AVCaptureSession.interruptionEndedNotification, .interruptionEnded),
            ]
            for (name, event) in events {
                let observer = center.addObserver(
                    forName: name, object: session, queue: nil
                ) { [weak self] notification in
                    let detail = Self.sessionEventDetail(notification)
                    guard let self else { return }
                    self.captureQueue.async { [weak self] in self?.handle(event, detail: detail) }
                }
                sessionObservers.append(observer)
            }
        }

        private enum SessionEvent {
            case runtimeError, interrupted, interruptionEnded
        }

        private static func sessionEventDetail(_ notification: Notification) -> String {
            if let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError {
                return "\(error.domain) \(error.code)"
            }
            #if os(iOS) && !targetEnvironment(macCatalyst)
                if let reason = notification.userInfo?[AVCaptureSessionInterruptionReasonKey]
                    as? Int
                {
                    return "reason \(reason)"
                }
            #endif
            return ""
        }

        private func handle(_ event: SessionEvent, detail: String) {
            dispatchPrecondition(condition: .onQueue(captureQueue))
            guard wantsCapture else { return }
            let now = Self.monotonicSeconds()
            switch event {
            case .runtimeError:
                log.error("UVC session runtime error \(detail, privacy: .public)")
                watchdog.runtimeError(at: now)
            case .interrupted:
                log.notice("UVC session interrupted \(detail, privacy: .public)")
                watchdog.interrupted()
                // Nothing arrives while another app holds the device: say so rather than leave a
                // frozen frame up.
                publish(.starting)
            case .interruptionEnded:
                log.notice("UVC session interruption ended")
                watchdog.interruptionEnded(at: now)
            }
            pollWatchdog()
        }

        // MARK: - Watchdog (capture queue only)

        private func startWatchdogTimer() {
            dispatchPrecondition(condition: .onQueue(captureQueue))
            guard watchdogTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: captureQueue)
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.pollWatchdog() }
            timer.resume()
            watchdogTimer = timer
        }

        private func pollWatchdog() {
            dispatchPrecondition(condition: .onQueue(captureQueue))
            guard wantsCapture else { return }
            guard case .restart(let reason) = watchdog.poll(at: Self.monotonicSeconds()) else {
                return
            }
            counters.withLock { $0.restarts &+= 1 }
            log.notice("UVC watchdog restarting the session: \(String(describing: reason), privacy: .public)")
            restartSession()
        }

        /// Tears the running session down and brings it up again around whatever is attached.
        private func restartSession() {
            dispatchPrecondition(condition: .onQueue(captureQueue))
            if session.isRunning { session.stopRunning() }
            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
            isRunning = false
            currentDevice = nil
            pendingStreamingState = nil
            // Frames buffered from the session being replaced are stale.
            fence.advance()
            publish(.starting)
            configureAndRun()
        }

        private static func monotonicSeconds() -> Double {
            Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
        }

        // MARK: - Session configuration (capture queue only)

        private func configureAndRun() {
            dispatchPrecondition(condition: .onQueue(captureQueue))
            guard wantsCapture else { return }
            guard let device = Self.attachedCaptureDevice(selectedID: selectedDeviceID) else {
                if isRunning || currentDevice != nil {
                    if session.isRunning { session.stopRunning() }
                    session.inputs.forEach(session.removeInput)
                    session.outputs.forEach(session.removeOutput)
                    isRunning = false
                    currentDevice = nil
                    fence.advance()
                }
                setDeviceIdentity(nil)
                pendingStreamingState = nil
                watchdog.stopped()
                publish(.waitingForDevice)
                return
            }
            // Already streaming from this exact device: an unrelated attach event, so leave the
            // running session alone rather than restarting it and dropping frames.
            if isRunning, currentDevice?.uniqueID == device.uniqueID { return }
            if currentDevice != nil { fence.advance() }
            // A new or restarted session reports its own format and colorimetry on its first
            // frame, and its first picture always passes the repeat filter.
            reportedColorimetry = false
            repeatFilter.reset()
            let identity = Self.identity(modelID: device.modelID, uniqueID: device.uniqueID)
            setDeviceIdentity(identity)
            // The raw IDs the identity is read from, for a device whose IDs are not understood.
            let ids = "model \(device.modelID) unique \(device.uniqueID)"
            let usb = identity?.description ?? "unread"
            log.info("UVC device \(ids, privacy: .public) USB \(usb, privacy: .public)")

            let selectedFormat: String?
            do {
                selectedFormat = try configure(for: device)
            } catch {
                watchdog.stopped()
                publish(
                    .failed(
                        reason:
                            "The capture device couldn't be opened: \(error.localizedDescription)"
                    ))
                return
            }
            if !session.isRunning { session.startRunning() }
            isRunning = session.isRunning
            currentDevice = device
            guard isRunning else {
                watchdog.stopped()
                publish(.failed(reason: "The capture session didn't start."))
                return
            }
            // Live only once a frame arrives: a device with no signal behind it stays `starting`,
            // and the watchdog restarts it.
            pendingStreamingState = .streaming(
                deviceName: device.localizedName, format: selectedFormat)
            watchdog.sessionStarted(at: Self.monotonicSeconds())
        }

        /// Returns a human-readable description of the format actually selected, if one was.
        @discardableResult
        private func configure(for device: AVCaptureDevice) throws -> String? {
            session.beginConfiguration()
            defer { session.commitConfiguration() }

            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
            // The capture device's own `activeFormat` decides the resolution, not a preset ladder:
            // presets describe built-in cameras and would quietly downscale an HDMI signal.
            session.sessionPreset = .inputPriority

            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                throw UVCError.cannotAddInput
            }
            session.addInput(input)

            let output = AVCaptureVideoDataOutput()
            // A monitor shows the newest frame or it is not a monitor: never queue behind a slow bake.
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: captureQueue)
            guard session.canAddOutput(output) else {
                throw UVCError.cannotAddOutput
            }
            session.addOutput(output)

            // AVFoundation will happily crop a capture connection on our behalf, and both mechanisms
            // are silent: video stabilization reserves a margin (~10%) to swing the frame around in,
            // and the scale-and-crop factor is a plain zoom. Neither has any business on a monitor
            // feed: the operator is judging framing, so the one guarantee that matters is that what
            // the camera sent is what reaches the screen. Set both explicitly rather than trusting
            // the defaults for an external device.
            if let connection = output.connection(with: .video) {
                if connection.isVideoStabilizationSupported {
                    connection.preferredVideoStabilizationMode = .off
                }
                connection.videoScaleAndCropFactor = 1
            }

            let selected: String?
            if let requestedMode {
                guard
                    let choice = UVCCaptureFormatPolicy.requested(
                        requestedMode, in: Self.formatOptions(device))
                else { throw UVCError.unsupportedMode }
                try apply(choice, to: device)
                selected =
                    "\(requestedMode.width)x\(requestedMode.height) @\(Self.rateLabel(choice.mode.framesPerSecond))"
            } else {
                selected = selectBestFormat(on: device)
            }
            // YCbCr, never RGB: the matrix is ours to decide (see `CaptureFrameColorimetry`). Set
            // after the format choice, so the request follows the active format's own layout.
            let deviceFormat = CMFormatDescriptionGetMediaSubType(
                device.activeFormat.formatDescription)
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String:
                    CaptureFrameColorimetry.outputPixelFormat(
                        deviceFormat: deviceFormat,
                        available: output.availableVideoPixelFormatTypes)
            ]
            return selected
        }

        /// True for a 16:9 mode: the shape a camera's HDMI output actually is, as opposed to the
        /// DCI (256:135) modes a 4K-capable link also advertises.
        public static func isBroadcastShaped(_ dimensions: CMVideoDimensions) -> Bool {
            UVCCaptureFormatPolicy.isBroadcastShaped(
                width: Int(dimensions.width), height: Int(dimensions.height))
        }

        /// The device's formats as values the format policy decides over.
        private static func formatOptions(_ device: AVCaptureDevice) -> [UVCCaptureFormatOption] {
            device.formats.map { format in
                let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                return UVCCaptureFormatOption(
                    width: Int(dimensions.width), height: Int(dimensions.height),
                    frameRateRanges: format.videoSupportedFrameRateRanges.compactMap {
                        $0.minFrameRate <= $0.maxFrameRate
                            ? $0.minFrameRate...$0.maxFrameRate : nil
                    })
            }
        }

        /// Sets the chosen format, and its rate when the choice names one.
        private func apply(_ choice: UVCCaptureFormatChoice, to device: AVCaptureDevice) throws {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.activeFormat = device.formats[choice.formatIndex]
            if let rate = choice.framesPerSecond {
                // 600 000 holds every NTSC duration exactly (23.976 is 25 025 of them).
                let duration = CMTime(seconds: 1 / rate, preferredTimescale: 600_000)
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
            }
        }

        /// A rate for the operator: whole rates bare, NTSC rates to two places.
        static func rateLabel(_ rate: Double) -> String {
            rate == rate.rounded() ? "\(Int(rate))" : String(format: "%.2f", rate)
        }

        /// Picks the best format the device can actually feed (`UVCCaptureFormatPolicy`), at the
        /// camera's own rate when the chosen resolution offers it, and returns a description.
        @discardableResult
        private func selectBestFormat(on device: AVCaptureDevice) -> String? {
            let options = Self.formatOptions(device)
            #if DEBUG
                let census =
                    options
                    .map { "\($0.width)x\($0.height)@\(Int($0.maximumFrameRate.rounded()))" }
                    .joined(separator: ", ")
                print("UVC formats (\(options.count)): \(census)")
            #endif
            guard
                let choice = UVCCaptureFormatPolicy.automatic(
                    options, sourceFrameRate: sourceFrameRate)
            else { return nil }
            do {
                try apply(choice, to: device)
            } catch {
                // A device that refuses configuration still streams in its default format, which
                // is a worse picture but a working one: not worth failing the whole session over.
                return nil
            }
            let rate = Self.rateLabel(choice.mode.framesPerSecond)
            // "×" keeps the readout the operator already knows; the camera-rate mark says the
            // capture runs the camera's own cadence.
            return "\(choice.mode.width)×\(choice.mode.height) @\(rate)"
                + (choice.matchesSourceRate ? " (camera rate)" : "")
        }

        /// The modes an attached capture device offers, for the operator's mode list, without
        /// opening a session. Empty when the device is not attached.
        @MainActor public static func captureModes(deviceID: String) -> [UVCCaptureMode] {
            guard isSupportedHardware,
                let device = discoverCaptureDevices().first(where: { $0.uniqueID == deviceID })
            else { return [] }
            return UVCCaptureFormatPolicy.offeredModes(formatOptions(device))
        }

        /// The device the automatic choice would open (or `selectedID`'s), without a session.
        @MainActor public static func attachedDeviceID(selectedID: String? = nil) -> String? {
            guard isSupportedHardware else { return nil }
            return attachedCaptureDevice(selectedID: selectedID)?.uniqueID
        }

        /// The attached capture device's product name, without opening a session.
        ///
        /// Lets a connect flow say whether the dongle is there before committing to a capture
        /// session, which on this path is the operator's whole question.
        @MainActor public static var attachedDeviceName: String? {
            guard isSupportedHardware else { return nil }
            return attachedCaptureDevice()?.localizedName
        }

        /// External devices visible to the operator, without opening capture or requesting access.
        @MainActor public static var availableCaptureDevices: [(id: String, name: String)] {
            discoverCaptureDevices().map { ($0.uniqueID, $0.localizedName) }
        }

        private static func discoverCaptureDevices() -> [AVCaptureDevice] {
            #if targetEnvironment(macCatalyst)
                // Mac Catalyst files every camera as built in and answers `.external` with nothing.
                AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.external, .builtInWideAngleCamera], mediaType: .video,
                    position: .unspecified
                ).devices.filter { UVCCaptureSelection.isCaptureHardware(modelID: $0.modelID) }
            #else
                AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.external], mediaType: .video, position: .unspecified
                ).devices
            #endif
        }

        private static func attachedCaptureDevice(selectedID: String? = nil) -> AVCaptureDevice? {
            let devices = discoverCaptureDevices()
            #if targetEnvironment(macCatalyst)
                let explicit = true
            #else
                let explicit = false
            #endif
            guard
                let id = UVCCaptureSelection.deviceID(
                    available: devices.map(\.uniqueID),
                    preferred: selectedID, requiresExplicitSelection: explicit)
            else { return nil }
            return devices.first { $0.uniqueID == id }
        }

        private func publish(_ state: UVCVideoSourceState) {
            Task { @MainActor [onStateChange] in onStateChange(state) }
        }

        private enum UVCError: LocalizedError {
            case cannotAddInput
            case cannotAddOutput
            case unsupportedMode

            var errorDescription: String? {
                switch self {
                case .cannotAddInput: "the session refused the capture device"
                case .cannotAddOutput: "the session refused the video output"
                case .unsupportedMode:
                    "the capture device does not support the selected resolution and frame rate"
                }
            }
        }

        // MARK: - Signal colorimetry

        /// What the capture chain CLAIMS the signal is, read from each device's first frame.
        /// Two distinct field reports hide in one "the HDMI picture looks wrong": a camera sending
        /// its recording gamma over HDMI (log/HLG: flat or green-tinted until the monitoring LUT is
        /// applied; fixed on the CAMERA's HDMI output setting), and a dongle mis-tagging matrix or
        /// range (our side; would need an override this readout is the evidence for). Without the
        /// readout, both look like "the app shifted my colors".
        public var onSignalColorimetry: (@MainActor (String) -> Void)?
        private var reportedColorimetry = false

        private func reportSignalColorimetryOnce(of pixelBuffer: CVPixelBuffer) {
            guard !reportedColorimetry else { return }
            reportedColorimetry = true
            func tag(_ key: CFString) -> String {
                guard let value = CVBufferCopyAttachment(pixelBuffer, key, nil) as? String else {
                    return "untagged"
                }
                return Self.shortColorimetryName(value)
            }
            let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
            var summary =
                "\(tag(kCVImageBufferColorPrimariesKey))/\(tag(kCVImageBufferTransferFunctionKey))"
                + "/\(tag(kCVImageBufferYCbCrMatrixKey)) \(CaptureFrameColorimetry.fourCC(format))"
            // The matrix the picture is actually decoded with, when it is not the one claimed.
            if CaptureFrameColorimetry.isYCbCr(format) {
                let claimed = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil)
                let decoded = CaptureFrameColorimetry.decodingMatrix(
                    tagged: claimed as? String, height: CVPixelBufferGetHeight(pixelBuffer))
                if claimed as? String != decoded {
                    summary += " → \(Self.shortColorimetryName(decoded))"
                }
            }
            summary += Self.calibrationReadout(captureDeviceIdentity)
            log.info("UVC signal colorimetry: \(summary, privacy: .public)")
            Task { @MainActor [onSignalColorimetry] in onSignalColorimetry?(summary) }
        }

        /// The device's USB identity, when it could be read, and whether the HDMI capture
        /// correction applies: the line that shows on hardware how the picture is decoded.
        static func calibrationReadout(_ identity: CaptureDeviceIdentity?) -> String {
            let usb = identity.map { " · USB \($0)" } ?? " · USB ID unread"
            let calibrated = !CaptureCalibration.forDevice(identity).isIdentity
            return usb + (calibrated ? " · calibrated" : "")
        }

        /// The CoreVideo constants' raw values, shortened to what an operator can read; anything
        /// unrecognised passes through raw (still evidence).
        static func shortColorimetryName(_ raw: String) -> String {
            switch raw {
            case "ITU_R_709_2": "709"
            case "ITU_R_601_4": "601"
            case "ITU_R_2020": "2020"
            case "ITU_R_2100_HLG": "HLG"
            case "SMPTE_ST_2084_PQ", "SMPTE_ST_2084": "PQ"
            case "sRGB", "IEC_sRGB": "sRGB"
            default: raw
            }
        }

        // MARK: - Frame delivery

        public func captureOutput(
            _ output: AVCaptureOutput,
            didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
        ) {
            counters.withLock { $0.captureDropped &+= 1 }
        }

        public func captureOutput(
            _ output: AVCaptureOutput,
            didOutput sampleBuffer: CMSampleBuffer,
            from connection: AVCaptureConnection
        ) {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let now = Self.monotonicSeconds()
            // Any frame, repeat or not, proves the signal is alive.
            if watchdog.frameArrived(at: now), let live = pendingStreamingState {
                // Published before the colorimetry readout, which amends the streaming state.
                publish(live)
            }
            guard repeatFilter.admits(fingerprint: CaptureFrameFingerprint.of(pixelBuffer), at: now)
            else {
                counters.withLock { $0.repeated &+= 1 }
                return
            }
            // Read the claim before the decision overwrites it, then decide for every consumer.
            reportSignalColorimetryOnce(of: pixelBuffer)
            CaptureFrameColorimetry.prepareForDisplay(pixelBuffer)
            // The capture clock is the host clock; nanoseconds of the frame's presentation time.
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let timeNs = pts.isNumeric ? Int64(CMTimeGetSeconds(pts) * 1_000_000_000) : 0
            counters.withLock { $0.captured &+= 1 }
            #if targetEnvironment(macCatalyst)
                // Desktop diagnostic only; the iPad capture path is unchanged.
                if CaptureFrameLevel.isBlack(pixelBuffer) {
                    log.notice("capture frame black at \(timeNs, privacy: .public)")
                }
            #endif
            let lease = fence.lease(pixelBuffer, timeNs: timeNs)
            switch framesContinuation.yield(lease) {
            case .dropped(let previous):
                previous.release()
                counters.withLock { $0.consumerReplaced &+= 1 }
            case .terminated: lease.release()
            case .enqueued: break
            @unknown default: lease.release()
            }
        }
    }

    /// Whether a captured frame is black throughout, read from a sparse grid of its luma. A
    /// diagnostic for picture dropouts upstream of the app: the camera's HDMI or the capture device.
    enum CaptureFrameLevel {
        static func isBlack(_ frame: CVPixelBuffer) -> Bool {
            CVPixelBufferLockBaseAddress(frame, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
            let format = CVPixelBufferGetPixelFormatType(frame)
            let planar = CVPixelBufferIsPlanar(frame)
            guard
                let base = planar
                    ? CVPixelBufferGetBaseAddressOfPlane(frame, 0)
                    : CVPixelBufferGetBaseAddress(frame)
            else { return false }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let width = planar ? CVPixelBufferGetWidthOfPlane(frame, 0) : CVPixelBufferGetWidth(frame)
            let height = planar ? CVPixelBufferGetHeightOfPlane(frame, 0) : CVPixelBufferGetHeight(frame)
            let row = planar ? CVPixelBufferGetBytesPerRowOfPlane(frame, 0) : CVPixelBufferGetBytesPerRow(frame)
            // The grid needs at least one sample per step: a smaller frame is not judged.
            guard width >= 16, height >= 8 else { return false }
            // Luma byte per pixel: the plane itself, every other byte of 2vuy/yuvs, or green of BGRA.
            let (step, offset): (Int, Int) =
                planar ? (1, 0)
                : format == kCVPixelFormatType_422YpCbCr8 ? (2, 1)
                : format == kCVPixelFormatType_422YpCbCr8_yuvs ? (2, 0) : (4, 1)
            var brightest = 0
            for y in stride(from: height / 16, to: height, by: height / 8) {
                for x in stride(from: width / 32, to: width, by: width / 16) {
                    brightest = max(brightest, Int(bytes[y * row + x * step + offset]))
                }
            }
            return brightest < 24
        }
    }
#endif

