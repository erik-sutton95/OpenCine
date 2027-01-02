#if canImport(Darwin) && canImport(os)
    import Foundation
    import OpenCineMedia
    import os

    private let connectionLogger = Logger(subsystem: "OpenCineNikon", category: "camera-connection")
    private let storageLogger = Logger(subsystem: "OpenCineNikon", category: "camera-storage")
    private let mediaLogger = Logger(subsystem: "OpenCineNikon", category: "camera-media")

    /// Operator approval of the pairing challenge reported by the body.
    public typealias NativePairingChallengeHandler = @Sendable (PTPIPPairingChallenge) async -> Bool

    /// Nikon's established PTP session over a serialized Wi-Fi or USB transport.
    /// Owns wire admission, transaction deadlines, live-view parsing and media operations.
    // SAFETY: the transport serializes transactions; mutable metrics use metricsLock.
    // Establishment-only state is mutated before the returned session is published.
    public final class NativeCameraSession: @unchecked Sendable {
        private init(
            host: String,
            transport: any CameraTransport,
            events: NikonEventReader,
            usbHandshake: USBEstablishmentDeadline? = nil,
            cameraName: String?,
            establishmentSummary: String,
            identity: NativeCameraIdentity,
            operationPolicy: ZCameraOperationPolicy = ZCameraOperationPolicy(operations: []),
            propertiesSupported: Set<UInt16> = [],
            vendorPropertiesSupported: Set<UInt32> = [],
            connectTrace: (@Sendable (String) -> Void)? = nil,
            onLiveViewObject: @escaping @Sendable (Data) -> Void = { _ in }
        ) {
            self.host = host
            self.connectTrace = connectTrace
            self.transport = transport
            self.events = events
            self.usbHandshake = usbHandshake
            self.cameraName = cameraName
            self.establishmentSummary = establishmentSummary
            self.identity = identity
            self.operationPolicy = operationPolicy
            self.propertiesSupported = propertiesSupported
            self.vendorPropertiesSupported = vendorPropertiesSupported
            self.onLiveViewObject = onLiveViewObject
        }

        /// Stable camera key: the IPv4 address over Wi-Fi, or a `usb:<device-id>` host key over USB-C.
        public let host: String
        /// One actual established-link identity for supplied operation authority.
        public let commandOwner: NikonCommandOwner? = NikonCommandOwner()
        private let focusRackRuns = NikonFocusRackRunRegistry()
        /// Nikon session identity.
        public let identity: NativeCameraIdentity
        /// Op selection driven by the body's advertised DeviceInfo operations.
        public let operationPolicy: ZCameraOperationPolicy
        /// Standard PIMA property codes the body advertises in DeviceInfo. Vendor
        /// `0xDxxx` codes are NEVER listed here - they only appear in the vendor
        /// discovery list below, so each space is gated on its own list.
        public let propertiesSupported: Set<UInt16>
        /// Vendor property codes advertised through vendor-code discovery (2- and
        /// 4-byte). Empty when discovery is unavailable or failed - vendor polls
        /// are then never skipped.
        public let vendorPropertiesSupported: Set<UInt32>

        /// Whether a steady-state poll of `property` can succeed on this body. Only a
        /// non-empty advertisement list for the property's own space may veto a poll;
        /// anything unknown stays pollable and relies on per-read error handling.
        public func supportsProperty(_ property: PTPPropertyCode) -> Bool {
            let raw = property.rawValue
            if raw < 0xD000 {
                guard !propertiesSupported.isEmpty else { return true }
                return propertiesSupported.contains(UInt16(truncatingIfNeeded: raw))
            }
            guard !vendorPropertiesSupported.isEmpty else { return true }
            // 4-byte extended codes may be advertised in either width.
            return vendorPropertiesSupported.contains(raw)
                || vendorPropertiesSupported.contains(raw & 0xFFFF)
        }

        private let transport: any CameraTransport
        private let events: NikonEventReader
        private let usbHandshake: USBEstablishmentDeadline?
        /// The establishment's connect-trace sink, kept for the live-view entry line. Lines are
        /// sanitized `ConnectAttemptDiagnostic` tokens.
        private let connectTrace: (@Sendable (String) -> Void)?
        private let onLiveViewObject: @Sendable (Data) -> Void
        private let cameraName: String?
        private var establishmentSummary: String
        private let metricsLock = NSLock()
        private(set) var lastCommandRoundTripMilliseconds: Double?
        /// `MovieRecProhibitionCondition` as read once live view first ran; guarded by `metricsLock`.
        private var movieRecordProhibitionAtLiveView: UInt32?
        /// Whether this session already traced its first live-view entry; guarded by `metricsLock`.
        private var liveViewEntryTraced = false
        /// Bytes-per-second across frame fetches. Guarded by `metricsLock` with the round-trip average
        /// above; read through `linkThroughput`.
        private var throughput = LinkThroughputSampler()
        /// The camera magnifier's window the latest picture shows (Focus Punch), nil while the
        /// picture is the whole frame. Taps on the picture map back through it, and recording puts
        /// the magnifier back first.
        private var magnifiedWindow: PTPLiveViewZoomWindow?

        /// The physical link kind carrying this session (drives transport labels in the UI).
        public var transportKind: CameraTransportKind { transport.kind }

        /// Nikon session read last command round trip milliseconds.
        public func readLastCommandRoundTripMilliseconds() -> Double? {
            metricsLock.lock()
            defer { metricsLock.unlock() }
            return lastCommandRoundTripMilliseconds
        }

        /// Folds one frame transfer into the link's measured throughput.
        private func recordFrameTransfer(bytes: Int, startedAt: Date) {
            let seconds = Date().timeIntervalSince(startedAt)
            metricsLock.lock()
            throughput.record(bytes: bytes, seconds: seconds)
            metricsLock.unlock()
        }

        /// Measured link throughput, or `nil` before the first frame. Same lock as the round-trip
        /// average: both are written from the streaming path and read from the main actor.
        public var linkThroughput: LinkThroughputSampler {
            metricsLock.lock()
            defer { metricsLock.unlock() }
            return throughput
        }

        private func recordCommandRoundTrip(_ result: PTPIPTransactionResult) {
            guard let timing = result.timing else { return }
            let milliseconds = timing.responseMilliseconds
            connectionLogger.debug(
                "PTP queue: \(timing.queueMilliseconds) ms, response: \(milliseconds) ms")
            metricsLock.lock()
            // EWMA, not a raw overwrite: this figure paces the between-frames polls and feeds the
            // link-health bars, and a single outlier used to swing the poll stride 4↔20 in one
            // sample. α=0.25 tracks genuine latency shifts within a few samples while absorbing
            // one-off jitter.
            if let previous = lastCommandRoundTripMilliseconds {
                lastCommandRoundTripMilliseconds = previous + 0.25 * (milliseconds - previous)
            } else {
                lastCommandRoundTripMilliseconds = milliseconds
            }
            metricsLock.unlock()
        }

        /// Establishes a Wi-Fi (PTP-IP) session: Init handshake on both TCP channels, then the shared
        /// open/pair/identify sequence.
        public static func establish(
            host rawHost: String,
            guid: Data,
            friendlyName: String = PTPIPInitiator.friendlyName,
            requestPairing: Bool = true,
            onPairingChallenge: NativePairingChallengeHandler? = nil,
            onEstablishmentDiagnostic: (@Sendable (String) -> Void)? = nil,
            onWakeProgress: (@Sendable (NikonBodyWake.Progress) -> Void)? = nil,
            onLiveViewObject: @escaping @Sendable (Data) -> Void = { _ in }
        ) async throws -> NativeCameraSession {
            let transport = try await PTPIPTransport.connect(
                host: rawHost,
                guid: guid,
                friendlyName: friendlyName,
                onWakeProgress: onWakeProgress
            )
            return try await establish(
                transport: transport,
                host: transport.host,
                cameraName: transport.cameraName,
                requestPairing: requestPairing,
                onPairingChallenge: onPairingChallenge,
                onEstablishmentDiagnostic: onEstablishmentDiagnostic,
                onLiveViewObject: onLiveViewObject
            )
        }

        /// Establishes a session over an already-connected transport (any link kind): OpenSession,
        /// optional pairing, app-control mode, and GetDeviceInfo. Closes the transport on failure.
        public static func establish(
            transport: any CameraTransport,
            host: String,
            cameraName: String?,
            requestPairing: Bool,
            onPairingChallenge: NativePairingChallengeHandler? = nil,
            onEstablishmentDiagnostic: (@Sendable (String) -> Void)? = nil,
            onLiveViewObject: @escaping @Sendable (Data) -> Void = { _ in }
        ) async throws -> NativeCameraSession {
            let usb = transport as? any USBEstablishingTransport
            let session = NativeCameraSession(
                host: host,
                transport: transport,
                events: NikonEventReader { try await transport.nextEvent() },
                usbHandshake: transport.kind == .usb
                    ? usb?.establishmentDeadline ?? USBEstablishmentDeadline() : nil,
                cameraName: cameraName,
                establishmentSummary: "",
                identity: NativeCameraIdentity(
                    host: host,
                    cameraName: cameraName ?? "Nikon camera",
                    manufacturer: "",
                    model: "",
                    deviceVersion: "",
                    serialNumber: "",
                    establishmentSummary: ""
                ),
                onLiveViewObject: onLiveViewObject
            )
            do {
                return try await withTaskCancellationHandler {
                    let established = try await session.openAndIdentify(
                        requestPairing: requestPairing,
                        onPairingChallenge: onPairingChallenge,
                        onStage: { onEstablishmentDiagnostic?("stage:\($0)") },
                        onConnectTrace: Self.connectTraceSink(onEstablishmentDiagnostic)
                    )
                    try Task.checkCancellation()
                    _ = try session.usbHandshake?.remaining()
                    try usb?.didEstablish()
                    return established
                } onCancel: {
                    // A started PTP-IP transaction outlives its caller's cancellation, so an
                    // abandoned Wi-Fi establishment lets go of the body here, at once: a retry must
                    // never open a second command channel to a one-initiator body while this one
                    // still waits on its OpenSession reply (audit H4). The ICC owner keeps
                    // any submitted native command reserved after the Swift waiter retires.
                    (transport as? PTPIPTransport)?.close()
                    usb?.close()
                }
            } catch {
                if !session.establishmentSummary.isEmpty {
                    onEstablishmentDiagnostic?(session.establishmentSummary)
                }
                // If OpenSession succeeded but a later step threw, the camera still holds the session
                // slot; a bare socket close leaves it stale and wedges the next retry. Graceful
                // CloseSession first (best-effort; a no-op if OpenSession never ran).
                await session.shutdown()
                throw error
            }
        }

        /// The connect-trace framing the establishment diagnostic sink reads: `connect.gate <line>`.
        private static func connectTraceSink(
            _ diagnostic: (@Sendable (String) -> Void)?
        ) -> (@Sendable (String) -> Void)? {
            guard let diagnostic else { return nil }
            return { diagnostic("connect.gate \($0)") }
        }

        /// Whether a failed establishment may be retried once in place, silently. Right after a
        /// camera-AP Wi-Fi join the ZR's PTP-IP endpoint can lag the network by a beat (connect
        /// refused / handshake timeout), or a just-released session slot can still read busy -
        /// transient failures an immediate second attempt clears.
        ///
        /// Never retried:
        /// - any attempt that requested pairing - a body on its pairing wizard must not be re-probed
        ///   (attempt 1 may have knocked it out of pairing mode) and a retry re-fires camera-side
        ///   pairing prompts;
        /// - failures with their own fallback or recovery copy (`savedProfileRequired` → re-pair
        ///   flow, `rejectedInitiator` → "create a Connect to PC profile", Local Network permission,
        ///   pairing errors);
        /// - `initFailed(.busy)` - the body TOLD us another initiator holds it; a 1 s retry cannot
        ///   succeed and doubles the init load on a session slot mid-handoff (audit M5, the
        ///   two-device wedge). The busy path gets its own slower single retry in the connect flow;
        /// - cancellation (the operator already abandoned the attempt).
        ///
        /// Errors outside `NativeCameraSessionError` are raw socket/NW failures - transient.
        public static func isRetryableEstablishFailure(_ error: Error, requestPairing: Bool) -> Bool
        {
            if requestPairing { return false }
            if error is CancellationError { return false }
            // The wake already asked the network and got no answer; a second in-place retry would
            // only run the same bounded wait again.
            if error is NikonBodyWake.SilentError { return false }
            guard let sessionError = error as? NativeCameraSessionError else { return true }
            switch sessionError {
            case .noHost, .localNetworkPermissionDenied, .pairingRejected,
                .pairingChallengeUnavailable, .savedProfileRequired,
                .initFailed(.rejectedInitiator), .initFailed(.busy):
                return false
            case .commandAuthorityExpired:
                return false
            // The body opens no session until the take ends; the recovery probes it slowly.
            case .cameraRecording:
                return false
            case .connectionFailed, .connectionClosed, .timeout, .unexpectedPacket,
                .invalidPacketLength, .operationRejected, .objectRatingRejected, .initFailed:
                return true
            }
        }

        /// Whether an establish failure is the body answering "another initiator holds me."
        public static func isBusyEstablishFailure(_ error: Error) -> Bool {
            guard let sessionError = error as? NativeCameraSessionError else { return false }
            if case .initFailed(.busy) = sessionError { return true }
            return false
        }

        /// Nikon session close.
        public func close() {
            focusRackRuns.requestStopCurrent()
            commandOwner?.retire()
            events.close()
            transport.close()
        }

        /// Graceful teardown: best-effort `CloseSession` (0x1003) so the camera releases its PTP
        /// session and connection slot immediately, THEN drop the sockets.
        ///
        /// Root cause of the field reconnect-wedge: the app used to close sockets without ever sending
        /// `CloseSession`. On a dropped/half-dead link the TCP FIN may never arrive, so the ZR holds
        /// the session slot until its own keepalive expires (30s+); a reconnect inside that window can
        /// wedge its PTP state machine hard enough to need a battery pull.
        ///
        /// Bounded so it can never stall teardown: the transact carries a 2s deadline, and on breach
        /// `executeTransaction` closes the command socket itself (waking any blocked send), so this
        /// returns within ~2s even on a dead link before `transport.close()` drops both sockets
        /// (command + event, so the event channel can't leak its own slot). `try?`: CloseSession to a
        /// dead/never-opened session fails fast and is ignored - teardown proceeds regardless.
        ///
        /// [verify-on-HW: confirm CloseSession-then-close makes the ZR release the slot and accept the
        /// next Init without the timeout→retry dance the logs show today.]
        public func shutdown() async {
            focusRackRuns.requestStopCurrent()
            commandOwner?.retire()
            // Over USB, ImageCaptureCore owns the PTP session (it opened it - that's why OpenSession
            // tolerates Session_Already_Open). Closing it behind ICC's back leaves the parked warm
            // session pointing at a dead PTP session, and the next adopt fails its first command
            // (ICC -21400). Wi-Fi keeps the graceful CloseSession - a wedged ZR slot otherwise
            // rejects the next Init. [verify-on-HW: USB disconnect → reconnect]
            if transport.kind != .usb {
                _ = try? await transact(operationCode: .closeSession, deadline: .seconds(2))
            }
            events.close()
            transport.close()
        }

        /// One cancellable subscription to the session's continuously serviced event channel.
        public func nextEvent() async throws -> PTPEvent {
            try await events.next()
        }

        /// Polls the camera's Nikon event queue (`GetEventEx` 0x941C) and returns the events it held.
        /// Nikon bodies deliver capture events (ObjectAdded, CaptureComplete) AND `DevicePropChanged`
        /// through THIS poll, not the PTP-IP event socket - so a shutter fired ON THE BODY, and a
        /// setting changed on the body, surface here. Callers poll it in every chrome (#268).
        /// Parameter1 = 0 clears the queue after the read so the same events aren't processed twice.
        /// Empty on any non-OK answer (the op is capability-checked by the caller). [verify-on-HW]
        public func pollDeviceEvents() async -> [PTPEvent] {
            guard
                let result = try? await transact(
                    operationCode: .getEventEx, parameters: [0], dataPhase: .dataIn),
                result.operationResponse.responseCode == .ok
            else { return [] }
            // A small, regular command - the honest RTT sample for poll pacing and link health.
            recordCommandRoundTrip(result)
            return PTPNikonEventList.parse(Array(result.data))
        }

        /// Enters remote live view in the Nikon MTP spec's order (``NikonLiveViewEntry``): no
        /// `StartLiveView` while `LiveViewProhibitionCondition` names a factor (throws
        /// ``NikonLiveViewProhibitedError``), `DeviceReady` polled only while it answers
        /// Device_Busy (any other refusal ends the attempt at once), and the first entry of the
        /// session reads `MovieRecProhibitionCondition` into the connect trace, now that live view
        /// fixes its value.
        public func startLiveView() async throws {
            try await requireLiveViewAllowed()
            let start = try await transact(operationCode: .startLiveView)
            guard start.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .startLiveView,
                    start.operationResponse.responseCode
                )
            }

            for _ in 0..<NikonLiveViewEntry.readinessPollLimit {
                let ready = try await transact(operationCode: .deviceReady)
                switch NikonLiveViewReadiness(response: ready.operationResponse.responseCode) {
                case .ready:
                    await traceFirstLiveViewEntry()
                    return
                case .keepPolling:
                    try await Task.sleep(
                        for: .milliseconds(NikonLiveViewEntry.readinessPollIntervalMilliseconds))
                case .refused(let response):
                    traceConnect(
                        NikonLiveViewEntry.traceLine(
                            cameraName: cameraName, readinessRefusal: response))
                    throw NativeCameraSessionError.operationRejected(.deviceReady, response)
                }
            }
            throw NativeCameraSessionError.timeout("Device readiness polling")
        }

        /// `MovieRecProhibitionCondition` (`0xD0A4`) as read when live view first ran this
        /// session, or `nil` before then or when the body did not answer.
        public var movieRecordProhibitionWhenLiveViewStarted: UInt32? {
            metricsLock.lock()
            defer { metricsLock.unlock() }
            return movieRecordProhibitionAtLiveView
        }

        /// Reads `LiveViewProhibitionCondition` until ``NikonLiveViewEntry/gate(_:read:)`` says
        /// start or refuse. A failed read is unknown and never blocks live view.
        private func requireLiveViewAllowed() async throws {
            guard supportsProperty(.liveViewProhibitionCondition) else { return }
            var read = 1
            while true {
                let data = try? await readCameraProperty(.liveViewProhibitionCondition)
                let prohibition = data.flatMap(NikonLiveViewProhibition.init(propertyData:))
                switch NikonLiveViewEntry.gate(prohibition, read: read) {
                case .start:
                    return
                case .wait:
                    read += 1
                    try await Task.sleep(
                        for: .milliseconds(NikonLiveViewEntry.prohibitionReadIntervalMilliseconds))
                case .refuse(let prohibition):
                    traceConnect(
                        NikonLiveViewEntry.traceLine(
                            cameraName: cameraName, liveViewProhibition: prohibition))
                    throw NikonLiveViewProhibitedError(prohibition: prohibition)
                }
            }
        }

        /// Diagnostics only, once per session: the record prohibition the body reports once live
        /// view runs. Before live view the spec leaves its value unfixed.
        private func traceFirstLiveViewEntry() async {
            let alreadyTraced = metricsLock.withLock {
                defer { liveViewEntryTraced = true }
                return liveViewEntryTraced
            }
            guard !alreadyTraced else { return }
            let value = (try? await readCameraProperty(.movieRecProhibitionCondition))
                .flatMap { $0.count >= 4 ? ByteCoding.readUInt32LE(Array($0), at: 0) : nil }
            metricsLock.withLock { movieRecordProhibitionAtLiveView = value }
            traceConnect(
                NikonLiveViewEntry.traceLine(cameraName: cameraName, movieRecordProhibition: value))
        }

        private func traceConnect(_ line: String?) {
            guard let line else { return }
            connectTrace?(line)
        }

        /// Nikon session stop live view.
        public func stopLiveView() async {
            _ = try? await transact(operationCode: .endLiveView)
        }

        /// Starts / stops movie recording to the card (Nikon StartMovieRecInCard / EndMovieRec).
        // MARK: - Still release (photography mode)

        /// Fires a still release. Activation-style: the OK response only confirms the release
        /// started - completion (including every frame of a burst, or a running bulb) is observed
        /// by polling ``pollStillReleaseReadiness()`` between live-view frames.
        public func initiateStillCapture(preserveFocus: Bool = false) async throws {
            try await initiateStillCapture(preserveFocus: preserveFocus, suppliedAdmission: nil)
        }
        public func initiateStillCapture(
            preserveFocus: Bool, admission: NikonCommandAdmission
        ) async throws {
            try await initiateStillCapture(
                preserveFocus: preserveFocus, suppliedAdmission: admission)
        }
        private func initiateStillCapture(
            preserveFocus: Bool, suppliedAdmission: NikonCommandAdmission?
        ) async throws {
            let op = operationPolicy.stillCaptureOperation
            // p1 = CaptureSort (see StillCapturePolicy), p2 targets the card.
            let captureSort = StillCapturePolicy.captureSortParameter(preserveFocus: preserveFocus)
            let parameters: [UInt32] =
                op == .initiateCaptureRecInMedia ? [captureSort, 0x0000] : []
            let result = try await transact(
                operationCode: op, parameters: parameters, dataPhase: .noDataOrDataIn,
                admission: suppliedAdmission)
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    op, result.operationResponse.responseCode)
            }
        }

        /// One `DeviceReady` poll after a still release.
        public func pollStillReleaseReadiness() async throws -> StillReleaseReadiness {
            let result = try await transact(operationCode: .deviceReady, dataPhase: .noDataOrDataIn)
            return StillCapturePolicy.releaseReadiness(result.operationResponse.responseCode)
        }

        /// Ends a bulb/time exposure or stops a running burst; frames captured so far are kept.
        public func terminateStillCapture() async throws {
            try await terminateStillCapture(suppliedAdmission: nil)
        }
        public func terminateStillCapture(admission: NikonCommandAdmission) async throws {
            try await terminateStillCapture(suppliedAdmission: admission)
        }
        private func terminateStillCapture(suppliedAdmission: NikonCommandAdmission?) async throws {
            let result = try await transact(
                operationCode: .terminateCapture, parameters: [0, 0], dataPhase: .noDataOrDataIn,
                admission: suppliedAdmission)
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .terminateCapture, result.operationResponse.responseCode)
            }
        }

        // MARK: - Open capture (the body's focus shift and interval timer)

        /// Starts the body's own focus shift or interval timer run (`InitiateOpenCaptureV`). The
        /// body shoots from its menu settings; each frame raises ObjectAdded, and
        /// `OpenCaptureComplete` (``PTPEvent/openCaptureCompletion``) arrives through the
        /// `GetEventEx` poll when the run ends. Gate on
        /// ``ZCameraOperationPolicy/supportsOpenCapture``. [verify-on-HW]
        public func startOpenCapture(_ sort: NikonOpenCaptureSort) async throws
            -> NikonOpenCaptureStart
        {
            let result: PTPIPTransactionResult
            do {
                result = try await transact(
                    operationCode: .initiateOpenCaptureV, parameters: [sort.rawValue],
                    dataPhase: .noDataOrDataIn)
            } catch {
                throw NikonOpenCaptureRefusal(rawResponseCode: nil)
            }
            guard result.operationResponse.responseCode == .ok else {
                throw NikonOpenCaptureRefusal(
                    rawResponseCode: result.operationResponse.rawResponseCode)
            }
            return NikonOpenCaptureStart(
                sort: sort, responseParameters: result.operationResponse.parameters)
        }

        /// Asks the body to stop its run (`TerminateOpenCaptureV`); frames taken are kept and
        /// `OpenCaptureComplete` follows. A run that already ended counts as stopped.
        public func stopOpenCapture() async throws {
            let result: PTPIPTransactionResult
            do {
                result = try await transact(
                    operationCode: .terminateOpenCaptureV, dataPhase: .noDataOrDataIn)
            } catch {
                throw NikonOpenCaptureRefusal(rawResponseCode: nil)
            }
            let code = result.operationResponse.rawResponseCode
            // 0x2018 Capture_Already_Terminated: nothing left to stop.
            guard code == PTPResponseCode.ok.rawValue || code == 0x2018 else {
                throw NikonOpenCaptureRefusal(rawResponseCode: code)
            }
        }

        /// The body's run state and its shots for `sort` (`GetOpenCaptureInfo`); nil when the body
        /// lacks the operation or does not answer.
        public func openCaptureInfo(_ sort: NikonOpenCaptureSort) async -> NikonOpenCaptureInfo? {
            guard operationPolicy.supportsOpenCapture,
                let result = try? await transact(
                    operationCode: .getOpenCaptureInfo, parameters: [sort.rawValue],
                    dataPhase: .dataIn),
                result.operationResponse.responseCode == .ok
            else { return nil }
            return NikonOpenCaptureInfo(data: result.data)
        }

        /// Nikon session start recording.
        public func startRecording() async throws {
            try await startRecording(suppliedAdmission: nil)
        }
        public func startRecording(admission: NikonCommandAdmission) async throws {
            try await startRecording(suppliedAdmission: admission)
        }
        private func startRecording(suppliedAdmission: NikonCommandAdmission?) async throws {
            // The body refuses to record while magnified (MovieRecProhibitionCondition bit 12), so
            // Focus Punch exits first; a body that is still settling gets one more try.
            let exitedPunch = magnifiedWindow != nil
            if exitedPunch {
                try? await writeCameraProperty(
                    NikonFocusPunch.exitWrite, suppliedAdmission: suppliedAdmission)
                magnifiedWindow = nil
            }
            var result = try await transact(
                operationCode: .startMovieRecInCard, admission: suppliedAdmission)
            if exitedPunch, result.operationResponse.responseCode != .ok {
                try await Task.sleep(for: .milliseconds(300))
                result = try await transact(
                    operationCode: .startMovieRecInCard, admission: suppliedAdmission)
            }
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .startMovieRecInCard, result.operationResponse.responseCode)
            }
        }

        /// Nikon session stop recording.
        public func stopRecording() async throws {
            try await stopRecording(suppliedAdmission: nil)
        }
        public func stopRecording(admission: NikonCommandAdmission) async throws {
            try await stopRecording(suppliedAdmission: admission)
        }
        private func stopRecording(suppliedAdmission: NikonCommandAdmission?) async throws {
            if suppliedAdmission?.admits(commandOwner) != false {
                focusRackRuns.requestStopCurrent()
            }
            let result = try await transact(
                operationCode: .endMovieRec, admission: suppliedAdmission)
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .endMovieRec, result.operationResponse.responseCode)
            }
        }

        /// Asks the body for a live-view frame size and compression byte.
        ///
        /// Best effort: a refused byte leaves the body on what it had. A refused compression
        /// byte steps once to the same grade's size-priority byte, because a Z50 takes only
        /// 0, 2 and 4 (``LiveViewQualityBias/compressionFallback(afterRefusing:)``).
        public func configureLiveView(size: UInt8 = 2, compression: UInt8 = 2) async {
            await setLiveViewByte(label: "lvSize", property: .liveViewImageSize, value: size)
            let compressionAnswer = await setLiveViewByte(
                label: "lvComp", property: .liveViewImageCompression, value: compression)
            if let compressionAnswer, compressionAnswer != .ok,
                let fallback = LiveViewQualityBias.compressionFallback(afterRefusing: compression)
            {
                await setLiveViewByte(
                    label: "lvComp", property: .liveViewImageCompression, value: fallback)
            }
        }

        /// Runs the read-only capability scan (``NikonCapabilityScanner``) one transaction at a
        /// time through the command gate, so live view keeps getting frames in between. Reads
        /// nothing while `isRecording`.
        public func capabilityScan(isRecording: Bool) async -> NikonCapabilityScanReport {
            var scanner = NikonCapabilityScanner(isRecording: isRecording)
            let started = ProcessInfo.processInfo.systemUptime
            while let request = scanner.nextRequest(
                now: ProcessInfo.processInfo.systemUptime - started)
            {
                do {
                    let result = try await transact(
                        operationCode: request.operation, parameters: request.parameters,
                        dataPhase: .dataIn)
                    scanner.record(.answered(result.operationResponse.responseCode, result.data))
                } catch {
                    scanner.record(.linkFailed)
                }
            }
            return scanner.report
        }

        /// Nikon session live view frame j p e g.
        public func liveViewFrameJPEG() async throws -> Data {
            // Always bounded: an unbounded fetch would hold the serial transaction gate forever if
            // the body wedges mid-frame (audit finding #14 - this was the one nil-deadline caller).
            try await liveViewFrame(deadline: .seconds(10)).jpeg
        }

        /// Fetches the next live-view frame. `deadline` bounds the fetch so a camera that accepts
        /// `GetLiveViewImageEx` but delivers no bytes can't hang forever: on breach the whole-
        /// transaction deadline closes the command socket, the fetch throws, and the streaming loop
        /// recovers (restart → reconnect). `nil` is unbounded - used only where a hang is separately
        /// backstopped. The streaming loop MUST pass a finite value: `LiveViewWatchdog` is a pure timer
        /// checked only BETWEEN frames, so it cannot interrupt a single fetch that never returns - and
        /// a stuck nil-deadline fetch holds the serial transaction gate, starving every other command
        /// ("connected but frozen, and all control dead").
        public func liveViewFrame(deadline: Duration? = nil) async throws -> PTPLiveViewFrame {
            // Deliberately NOT an RTT sample: a frame fetch carries the whole JPEG, so its duration
            // measures payload transfer, not command latency - feeding it into the poll pacing made
            // the stride react to picture size as if the link had slowed. Small commands
            // (`pollDeviceEvents`, keep-alive) own the RTT signal.
            //
            // It is exactly the right sample for THROUGHPUT, though, which is a different question
            // nobody was asking. On a narrow link that is the binding constraint - a body can answer a
            // keep-alive in 30 ms and still need a second and a half to move one frame.
            let startedAt = Date()
            let result = try await transact(
                operationCode: .getLiveViewImageEx, dataPhase: .dataIn, deadline: deadline)
            recordFrameTransfer(bytes: result.data.count, startedAt: startedAt)
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .getLiveViewImageEx,
                    result.operationResponse.responseCode
                )
            }
            onLiveViewObject(result.data)
            let frame = try PTPLiveViewObject.frame(from: result.data)
            magnifiedWindow = frame.zoomWindow
            return frame
        }

        /// Nikon session read camera property.
        public func readCameraProperty(_ property: PTPPropertyCode) async throws -> Data {
            try await readCameraProperty(property, admission: nil)
        }

        private func readCameraProperty(
            _ property: PTPPropertyCode, admission: NikonCommandAdmission?
        ) async throws -> Data {
            // Mirror the write path: 2-byte `0xDxxx` / PIMA props use standard
            // GetDevicePropValue (0x1015); only 4-byte extended `0x0001_Dxxx` props
            // use GetDevicePropValueEx (0x943B). Ex-reading 2-byte command tiles
            // (mic, grid) fails with an unknown response on the ZR.
            let op: PTPOperationCode =
                property.rawValue <= 0xFFFF ? .getDevicePropValue : .getDevicePropValueEx
            let result = try await transact(
                operationCode: op,
                parameters: [property.rawValue],
                dataPhase: .dataIn, admission: admission
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    op,
                    result.operationResponse.responseCode
                )
            }
            return result.data
        }

        /// Nikon session write camera property.
        public func writeCameraProperty(_ write: PTPCameraPropertyWrite) async throws {
            try await writeCameraProperty(write, suppliedAdmission: nil)
        }
        public func writeCameraProperty(
            _ write: PTPCameraPropertyWrite, admission: NikonCommandAdmission
        ) async throws {
            try await writeCameraProperty(write, suppliedAdmission: admission)
        }
        private func writeCameraProperty(
            _ write: PTPCameraPropertyWrite, suppliedAdmission: NikonCommandAdmission?
        ) async throws {
            // Observed interoperability behavior: 2-byte `0xDxxx` properties
            // use the standard PTP SetDevicePropValue (0x1016); only 4-byte extended `0x0001_Dxxx`
            // properties use the Nikon SetDevicePropValueEx (0x943C). Ex-writing a 2-byte
            // recording-format property (MovScreenSize/MovFileType) makes the ZR slam the connection.
            let op: PTPOperationCode =
                write.property.rawValue <= 0xFFFF ? .setDevicePropValue : .setDevicePropValueEx
            let result = try await transact(
                operationCode: op,
                parameters: [write.property.rawValue],
                dataPhase: .dataOut,
                dataOut: write.data, admission: suppliedAdmission
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    op, result.operationResponse.responseCode)
            }
        }

        /// Moves the live-view AF area to `(x, y)` in the camera's live-view coordinate space
        /// (`ChangeAfArea`, 2 params, no data phase). Unverified against hardware.
        ///
        /// A body mid-AF, mid-release, or still settling a focus-by-wire drive answers busy for a
        /// beat. A single `Device_Busy` used to drop the tap silently - which is how a focus-dial
        /// drag left tap-to-focus looking dead until a shutter release. Bounded retries, matching the
        /// Android facade's `changeAfArea`.
        public func changeAfArea(x: UInt32, y: UInt32) async throws {
            try await changeAfArea(x: x, y: y, suppliedAdmission: nil)
        }
        public func changeAfArea(
            x: UInt32, y: UInt32, admission: NikonCommandAdmission
        ) async throws {
            try await changeAfArea(x: x, y: y, suppliedAdmission: admission)
        }
        private func changeAfArea(
            x: UInt32, y: UInt32, suppliedAdmission: NikonCommandAdmission?
        ) async throws {
            // While magnified, the point is on the magnified picture: map it back to the frame.
            let point = magnifiedWindow.map { $0.wholePoint(x: Int(x), y: Int(y)) }
            let parameters = point.map { [UInt32($0.x), UInt32($0.y)] } ?? [x, y]
            for attempt in 0..<4 {
                let result = try await transact(
                    operationCode: .changeAfArea,
                    parameters: parameters,
                    dataPhase: .noDataOrDataIn, admission: suppliedAdmission
                )
                if result.operationResponse.responseCode == .ok { return }
                guard attempt < 3, result.operationResponse.responseCode == .deviceBusy else {
                    throw NativeCameraSessionError.operationRejected(
                        .changeAfArea,
                        result.operationResponse.responseCode
                    )
                }
                // Busy is often a drive whose end nobody has read back yet (ZT-02): read it.
                await settleDeviceReady()
                try await Task.sleep(for: .milliseconds(120))
            }
        }

        /// Switches between the PC-camera and remote control modes. Host-set capture-session
        /// values (the burst ceiling) only persist while remote mode is held; the body's dials
        /// lock during it, so callers bracket it as tightly as possible. Can be refused during
        /// a release/AF/cleaning - callers tolerate that.
        public func changeCameraMode(remote: Bool) async throws {
            try await changeCameraMode(remote: remote, suppliedAdmission: nil)
        }
        public func changeCameraMode(remote: Bool, admission: NikonCommandAdmission) async throws {
            try await changeCameraMode(remote: remote, suppliedAdmission: admission)
        }

        /// True once the operator chose remote mode for this session (`holdRemoteMode`).
        public var holdsRemoteMode: Bool { remoteModeLock.withLock { remoteModeHeld } }
        private let remoteModeLock = NSLock()
        /// Guarded by `remoteModeLock`: the shell reads it on the main actor while a command sets it.
        private var remoteModeHeld = false

        /// Enters remote mode and holds it until the session closes, so the app owns the values a
        /// dial body keeps on its dials in PC camera mode (`NikonPCCameraMode`). Leaving remote
        /// mode returns every host-set value to the dial positions, so while it is held a request
        /// to return to PC camera mode (a burst bracket closing, photo mode re-entry) sends
        /// nothing. Throws the camera's refusal (Change_CameraMode_Failed while it releases or
        /// focuses, Access_Denied while it records) and then holds nothing.
        public func holdRemoteMode(admission: NikonCommandAdmission? = nil) async throws {
            try await changeCameraMode(remote: true, suppliedAdmission: admission)
            remoteModeLock.withLock { remoteModeHeld = true }
        }

        private func changeCameraMode(remote: Bool, suppliedAdmission: NikonCommandAdmission?)
            async throws
        {
            if !remote, holdsRemoteMode { return }
            let result = try await transact(
                operationCode: .changeCameraMode,
                parameters: [remote ? 1 : 0],
                dataPhase: .noDataOrDataIn,
                admission: suppliedAdmission
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .changeCameraMode,
                    result.operationResponse.responseCode
                )
            }
        }

        /// Starts AF driving - the half-press equivalent (no params). Completion is confirmed via
        /// DeviceReady polling (busy while driving, an out-of-focus response on failure); MF and
        /// warning states return OK immediately without driving.
        public func afDrive() async throws {
            try await afDrive(suppliedAdmission: nil)
        }
        public func afDrive(admission: NikonCommandAdmission) async throws {
            try await afDrive(suppliedAdmission: admission)
        }
        private func afDrive(suppliedAdmission: NikonCommandAdmission?) async throws {
            let result = try await transact(
                operationCode: .afDrive,
                parameters: [],
                dataPhase: .noDataOrDataIn, admission: suppliedAdmission
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .afDrive,
                    result.operationResponse.responseCode
                )
            }
        }

        /// One manual-focus drive outcome, classified from the activation + readiness poll.
        public enum MFDriveOutcome: Sendable, Equatable {
            case complete
            case endOfTravel
            case stepTooSmall
            case refused(PTPResponseCode)
        }

        /// Drives manual focus by `pulses` toward near or infinity - an activation command whose
        /// completion is confirmed by the readiness poll (busy while the lens moves). End-of-travel
        /// and amount-too-small are outcomes, not errors. A refusal is a transient state (the
        /// stepping-motor lens still initializing, or autofocus momentarily active), not a lens
        /// verdict - the caller requeues and retries. [verify-on-HW]
        public func mfDrive(towardNear: Bool, pulses: UInt32) async -> MFDriveOutcome {
            let clamped = min(max(pulses, 1), 32767)
            guard
                let start = try? await transact(
                    operationCode: .mfDrive,
                    parameters: [towardNear ? 1 : 2, clamped],
                    dataPhase: .noDataOrDataIn
                )
            else { return .refused(.deviceBusy) }
            guard start.operationResponse.responseCode == .ok else {
                return .refused(start.operationResponse.responseCode)
            }
            // Bounded by `MFDriveChannelBudget`. Exhausting the ceiling used to return `.complete`
            // while the STM lens was still moving - native Z glass especially - so the next
            // `ChangeAfArea` answered busy until a body half-press (#272). Abort and refuse so a
            // tap can own the channel, and so a cancelled Task does not keep polling.
            for _ in 0..<MFDriveChannelBudget.readinessPollLimit {
                if Task.isCancelled { break }
                guard let ready = try? await transact(operationCode: .deviceReady) else { break }
                switch ready.operationResponse.responseCode {
                case .ok: return .complete
                case .deviceBusy:
                    try? await Task.sleep(
                        for: .seconds(MFDriveChannelBudget.readinessPollIntervalSeconds))
                case .mfDriveStepEnd: return .endOfTravel
                case .mfDriveStepInsufficiency: return .stepTooSmall
                case let other: return .refused(other)
                }
            }
            // The abort runs in its own task: both transports refuse to send for a cancelled task,
            // and a tap pre-empts the dial by cancelling it. The old in-task `AfDriveCancel` never
            // left the phone, the body was left mid-drive, and `ChangeAfArea` answered busy until
            // a half-press, release or zoom-ring nudge (ZT-02).
            await Task { await self.abortMFDrive() }.value
            return .refused(.deviceBusy)
        }

        /// Starts the power zoom toward `direction` at a menu `speed`, or stops it when `direction`
        /// is nil (`PowerZoomDrive` 0x9464). The body answers OK whenever a PZ lens is mounted,
        /// moving or not, so the caller confirms motion from `FocalLength`. Throws the body's
        /// refusal (Access_Denied without a PZ lens or during pixel shift). [verify-on-HW]
        public func powerZoom(_ direction: NikonPowerZoomDirection?, speed: Int) async throws {
            let result = try await transact(
                operationCode: .powerZoomDrive,
                parameters: NikonPowerZoom.parameters(direction, speed: speed),
                dataPhase: .noDataOrDataIn
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .powerZoomDrive, result.operationResponse.responseCode)
            }
        }

        /// Captures this established session with a thread-safe, revocable operator authority.
        /// The caller revokes authority synchronously before enqueueing lifecycle invalidation.
        public func focusRackAccess(
            isAdmitted: @escaping @Sendable () -> Bool
        ) -> NikonFocusRackAccess? {
            focusRackAccess(cadence: .standard, isAdmitted: isAdmitted)
        }

        /// Captures an immutable, opt-in rack cadence without changing ordinary manual focus.
        public func focusRackAccess(
            cadence: NikonFocusRackCadence, isAdmitted: @escaping @Sendable () -> Bool
        ) -> NikonFocusRackAccess? {
            guard let owner = commandOwner, owner.isActive else { return nil }
            let current: @Sendable () -> Bool = { owner.isActive && isAdmitted() }
            let admission = NikonCommandAdmission(owner: owner, isCurrent: current)
            return NikonFocusRackAccess(
                isCurrent: current,
                prepareRun: { current() && self.focusRackRuns.prepare(runID: $0) },
                requestStop: { self.focusRackRuns.requestStop(runID: $0) },
                driveChunk: { runID, towardNear, pulses in
                    guard current(), let receipt = self.focusRackRuns.receipt(runID: runID) else {
                        return .cancelledBeforeActivation
                    }
                    return await self.focusRackDrive(
                        towardNear: towardNear, pulses: pulses, cancellation: receipt,
                        suppliedAdmission: admission, cadence: cadence)
                },
                refreshSafety: { try await self.refreshFocusRackSafety(admission: admission) })
        }

        private func refreshFocusRackSafety(
            admission: NikonCommandAdmission
        ) async throws -> NikonFocusRackSafetySnapshot {
            let startedAt = ProcessInfo.processInfo.systemUptime
            var fresh = PTPCameraPropertySnapshot()
            for (property, minimumBytes) in NikonFocusRackSafetySnapshot.properties {
                guard supportsProperty(property) else {
                    throw NikonFocusRackAccessError.safetyUnavailable
                }
                let data = try await readCameraProperty(property, admission: admission)
                guard data.count >= minimumBytes,
                    ProcessInfo.processInfo.systemUptime - startedAt <= 2
                else { throw NikonFocusRackAccessError.safetyUnavailable }
                fresh = fresh.applying(property: property, data: data)
            }
            let result = try await transact(operationCode: .deviceReady, admission: admission)
            guard result.operationResponse.responseCode == .ok,
                ProcessInfo.processInfo.systemUptime - startedAt <= 2, admission.isCurrent
            else { throw NikonFocusRackAccessError.safetyUnavailable }
            return try NikonFocusRackSafetySnapshot(reported: fresh)
        }

        private func focusRackDrive(
            towardNear: Bool, pulses: UInt32, cancellation: NikonFocusRackCancellation,
            suppliedAdmission: NikonCommandAdmission, cadence: NikonFocusRackCadence
        ) async -> NikonFocusRackDriveOutcome {
            await withTaskCancellationHandler {
                // Transport gates reject cancelled tasks. Keep the admitted chunk's cleanup
                // alive independently, while caller cancellation only publishes its stop receipt.
                await Task.detached {
                    await self.executeFocusRackDrive(
                        towardNear: towardNear, pulses: pulses, cancellation: cancellation,
                        suppliedAdmission: suppliedAdmission, cadence: cadence)
                }.value
            } onCancel: {
                cancellation.requestStop()
            }
        }

        private func executeFocusRackDrive(
            towardNear: Bool, pulses: UInt32, cancellation: NikonFocusRackCancellation,
            suppliedAdmission: NikonCommandAdmission, cadence: NikonFocusRackCadence
        ) async -> NikonFocusRackDriveOutcome {
            guard let owner = commandOwner, owner.isActive else { return .uncertain }
            let admission = NikonCommandAdmission(owner: owner) {
                !cancellation.isStopRequested && suppliedAdmission.admits(owner)
            }
            var machine = NikonFocusRackDriveMachine(cadence: cadence)
            while true {
                switch machine.next(
                    stopRequested: cancellation.isStopRequested || !owner.isActive
                        || !suppliedAdmission.admits(owner))
                {
                case .finished(let outcome): return outcome
                case .wait(let seconds):
                    try? await Task.sleep(for: .seconds(seconds))
                case .activate:
                    do {
                        let response = try await transact(
                            operationCode: .mfDrive,
                            parameters: [towardNear ? 1 : 2, min(max(pulses, 1), 32767)],
                            admission: admission)
                        machine.received(
                            response.operationResponse.responseCode,
                            rawResponseCode: response.operationResponse.rawResponseCode)
                    } catch NativeCameraSessionError.commandAuthorityExpired {
                        return .cancelledBeforeActivation
                    } catch { machine.transportFailed() }
                case .poll:
                    do {
                        let response = try await transact(operationCode: .deviceReady)
                        machine.received(
                            response.operationResponse.responseCode,
                            rawResponseCode: response.operationResponse.rawResponseCode)
                    } catch { machine.transportFailed() }
                case .cancel:
                    do {
                        let response = try await transact(operationCode: .afDriveCancel)
                        machine.received(
                            response.operationResponse.responseCode,
                            rawResponseCode: response.operationResponse.rawResponseCode)
                    } catch { machine.transportFailed() }
                }
            }
        }

        /// Ends a focus-by-wire drive that was not read to completion: `AfDriveCancel`, then
        /// `DeviceReady` until the body stops answering busy, so the command that follows (a tap's
        /// `ChangeAfArea`) is not refused. Best effort; a dead channel fails fast.
        private func abortMFDrive() async {
            _ = try? await transact(operationCode: .afDriveCancel)
            await settleDeviceReady()
        }

        /// Polls `DeviceReady` while the body answers busy, within `MFDriveChannelBudget`. Reading
        /// the result back is how Nikon reports a drive's end; a body whose result nobody reads
        /// keeps refusing other commands. [verify-on-HW]
        private func settleDeviceReady() async {
            for _ in 0..<MFDriveChannelBudget.settlePollLimit {
                guard let ready = try? await transact(operationCode: .deviceReady),
                    ready.operationResponse.responseCode == .deviceBusy
                else { return }
                try? await Task.sleep(
                    for: .seconds(MFDriveChannelBudget.readinessPollIntervalSeconds))
            }
        }

        /// Nikon session af drive cancel.
        public func afDriveCancel() async throws {
            let result = try await transact(
                operationCode: .afDriveCancel,
                parameters: [],
                dataPhase: .noDataOrDataIn
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .afDriveCancel,
                    result.operationResponse.responseCode
                )
            }
        }

        /// Nikon session end tracking.
        public func endTracking() async throws {
            let result = try await transact(
                operationCode: .endTracking,
                parameters: [],
                dataPhase: .noDataOrDataIn
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .endTracking,
                    result.operationResponse.responseCode
                )
            }
        }

        /// Nikon session wait until device ready.
        public func waitUntilDeviceReady(
            maxAttempts: Int = 20, interval: Duration = .milliseconds(50)
        )
            async throws
        {
            for _ in 0..<maxAttempts {
                let ready = try await transact(operationCode: .deviceReady)
                if ready.operationResponse.responseCode == .ok { return }
                try await Task.sleep(for: interval)
            }
            throw NativeCameraSessionError.timeout("Device readiness polling after focus reset")
        }

        /// Reads the `MovScreenSize` descriptor and returns the camera's advertised recording modes
        /// (exact packed values + labels) so the app only ever writes valid ones.
        public func screenSizeModes() async throws -> [PTPCameraScreenSizeMode] {
            let result = try await transact(
                operationCode: .getDevicePropDescEx,
                parameters: [PTPPropertyCode.movieRecordScreenSize.rawValue],
                dataPhase: .dataIn
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .getDevicePropDescEx, result.operationResponse.responseCode)
            }
            return PTPCameraPropertyDecoders.screenSizeModes(fromDescriptor: result.data)
        }

        /// Reads the `MovFileType` descriptor and returns the camera's advertised codecs (exact values
        /// + labels), so the app only ever writes a codec/depth/container the body supports.
        public func fileTypeModes() async throws -> [PTPCameraFileTypeMode] {
            let values = try await describeCameraPropertyEnum(.movieFileType, valueByteCount: 4)
            return PTPCameraPropertyDecoders.fileTypeModes(fromEnum: values)
        }

        /// Reads a moded control's descriptor enum (`property`, value width `valueByteCount`) and maps it
        /// to picker option labels the body supports - empty if the property isn't an enumeration here.
        /// Used to drive the AF / shutter / WB-preset wheels from the camera rather than hardcoded lists.
        public func controlOptions(
            for property: PTPPropertyCode,
            valueByteCount: Int
        ) async throws -> [String] {
            let values = try await describeCameraPropertyEnum(
                property, valueByteCount: valueByteCount)
            return PTPCameraPropertyDecoders.optionLabels(for: property, rawValues: values)
        }

        /// Reads a standard-space string property's descriptor enum (ImageSize) via plain
        /// GetDevicePropDesc - 2-byte codes never route through the extended describe op.
        public func stringEnumOptions(for property: PTPPropertyCode) async throws -> [String] {
            let result = try await transact(
                operationCode: .getDevicePropDesc,
                parameters: [property.rawValue],
                dataPhase: .dataIn
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .getDevicePropDesc, result.operationResponse.responseCode)
            }
            return PTPCameraPropertyDecoders.devicePropDescStringEnumValues(data: result.data)
        }

        /// Nikon session describe camera property enum.
        public func describeCameraPropertyEnum(
            _ property: PTPPropertyCode,
            valueByteCount: Int
        ) async throws -> [UInt32] {
            let result = try await transact(
                operationCode: .getDevicePropDescEx,
                parameters: [property.rawValue],
                dataPhase: .dataIn
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .getDevicePropDescEx,
                    result.operationResponse.responseCode
                )
            }
            return PTPCameraPropertyDecoders.devicePropDescEnumValues(
                data: result.data,
                valueByteCount: valueByteCount
            )
        }

        /// Observes exact scalar descriptor facts on the established serialized session.
        /// The legacy enum API and all existing write and discovery policies stay independent.
        public func observeCameraPropertyDescriptor(
            _ property: PTPPropertyCode, valueByteCount: Int
        ) async -> NikonDescriptorObservation {
            let operation = PTPOperationCode.getDevicePropDescEx
            do {
                let result = try await transact(
                    operationCode: operation, parameters: [property.rawValue], dataPhase: .dataIn)
                guard result.operationResponse.responseCode == .ok else {
                    return .rejected(
                        operation: operation,
                        response: result.operationResponse.rawResponseCode)
                }
                guard
                    let descriptor = NikonScalarPropertyDescriptor.parse(
                        result.data, property: property.rawValue, valueByteCount: valueByteCount)
                else { return .init(outcome: .malformed, operation: operation) }
                return .init(outcome: .described, descriptor: descriptor, operation: operation)
            } catch {
                return .init(outcome: .transportFailed, operation: operation)
            }
        }

        /// Reads the recording card's capacity and free space.
        ///
        /// The ZR is dual-slot and its plain `GetStorageIDs` returns placeholder per-slot IDs (the
        /// "no card" form, low bit 0) even with a card present - `GetStorageInfo` rejects those with
        /// `Store_Not_Available` (why the first attempt failed on a real body). So gather the *valid*
        /// IDs from `GetVendorStorageIDs` (falling back to the standard list), probe each, and return
        /// the first slot holding a card; nil only when no slot answers (empty / all rejected).
        public func readStorageInfo() async throws -> PTPStorageInfo? {
            let slots = await readAllStorageInfo()
            return slots.first?.info
        }

        /// Reads capacity and free space for every usable storage slot (dual-slot bodies).
        public func readAllStorageInfo() async -> [(id: UInt32, info: PTPStorageInfo)] {
            let usableIDs = await usableStorageIDs()
            guard !usableIDs.isEmpty else {
                storageLogger.error(
                    "no usable storage IDs from GetVendorStorageIDs / GetStorageIDs")
                return []
            }

            var results: [(UInt32, PTPStorageInfo)] = []
            for storageID in usableIDs {
                guard
                    let infoResult = try? await transact(
                        operationCode: .getStorageInfo,
                        parameters: [storageID],
                        dataPhase: .dataIn
                    ), infoResult.operationResponse.responseCode == .ok,
                    let info = PTPStorageInfo(Array(infoResult.data))
                else {
                    continue
                }
                results.append((storageID, info))
            }
            if results.isEmpty {
                storageLogger.error(
                    "no storage slot returned usable info (cards empty or all rejected)")
            }
            return results
        }

        /// Reads every card plus the body's slot assignment (`PrimarySlot`, `ActiveSlot`), so the
        /// shots counter and remote releases follow the card the body writes stills to.
        public func readCardSlots() async -> NikonCardSlotReadout {
            let storage = await readAllStorageInfo()
            return NikonCardSlotReadout(
                storage: storage,
                primarySlot: await slotDescriptor(.primarySlot),
                activeSlot: await slotDescriptor(.activeSlot))
        }

        /// Reads the stored names of the custom (and cloud) Picture Control slots of the photo or
        /// video menu: one `GetPicCtrlDataList` (0x9443) where the body has it, else
        /// `GetPicCtrlData` (0x90CC) per custom slot, as on Z6, Z6II and Z fc (Nikon MTP spec, ZR).
        /// Nil when the body answers neither, so a caller keeps the numbered labels.
        public func readPictureControlNames(video: Bool) async -> NikonPictureControlNames? {
            let menu: UInt32 = video ? 1 : 0
            if !operationPolicy.isKnown || operationPolicy.supports(.getPicCtrlDataList),
                let result = try? await transact(
                    operationCode: .getPicCtrlDataList, parameters: [0xFFFF_FFFF, menu],
                    dataPhase: .dataIn),
                result.operationResponse.responseCode == .ok,
                let names = NikonPictureControlNames.parseList(result.data)
            {
                return names
            }
            guard operationPolicy.supports(.getPicCtrlData) else { return nil }
            var names: [UInt16: String] = [:]
            for item in NikonPictureControlNames.customItems {
                // p2 0 = current values; the menu parameter is optional, so photo leaves it out.
                let parameters = [UInt32(item), 0] + (video ? [menu] : [])
                guard
                    let result = try? await transact(
                        operationCode: .getPicCtrlData, parameters: parameters, dataPhase: .dataIn),
                    result.operationResponse.responseCode == .ok,
                    let name = NikonPictureControlNames.registrationName(inDataSet: result.data)
                else { continue }
                names[item] = name
            }
            return NikonPictureControlNames(names: names)
        }

        /// Points remote releases at the stills card when the body lets the host choose
        /// (``NikonCardSlotReadout/activeSlotAlignment``). Returns whether a write was accepted.
        @discardableResult
        public func alignActiveSlotToStillsCard(_ readout: NikonCardSlotReadout) async -> Bool {
            guard let value = readout.activeSlotAlignment else { return false }
            do {
                try await writeCameraProperty(
                    PTPCameraPropertyWrite(property: .activeSlot, data: Data(value)))
                return true
            } catch {
                storageLogger.error("ActiveSlot alignment rejected: \(String(describing: error))")
                return false
            }
        }

        /// A slot property's scalar descriptor at whichever width the body reports. 2-byte codes go
        /// through plain GetDevicePropDesc, as the slot writes and Android's reads do.
        private func slotDescriptor(
            _ property: PTPPropertyCode
        ) async -> NikonScalarPropertyDescriptor? {
            guard supportsProperty(property) else { return nil }
            let operation: PTPOperationCode =
                property.rawValue <= 0xFFFF ? .getDevicePropDesc : .getDevicePropDescEx
            guard
                let result = try? await transact(
                    operationCode: operation, parameters: [property.rawValue], dataPhase: .dataIn),
                result.operationResponse.responseCode == .ok
            else { return nil }
            for width in [1, 2] {
                if let descriptor = NikonScalarPropertyDescriptor.parse(
                    result.data, property: property.rawValue, valueByteCount: width)
                {
                    return descriptor
                }
            }
            return nil
        }

        /// Fetches and parses a StorageIDArray via the given op (`GetStorageIDs`/`GetVendorStorageIDs`),
        /// logging the result. Returns [] on rejection so the caller can fall back to the other op.
        private func storageIDList(via operationCode: PTPOperationCode) async -> [UInt32] {
            guard
                let result = try? await transact(operationCode: operationCode, dataPhase: .dataIn),
                result.operationResponse.responseCode == .ok
            else {
                return []
            }
            return PTPStorageIDs.parse(Array(result.data))
        }

        /// Gathers the *valid* (card-present) storage IDs, preferring `GetVendorStorageIDs` and falling
        /// back to the standard list, de-duplicated and stripped of placeholder/empty IDs. Shared by
        /// `readStorageInfo` (capacity) and `listClips` (object enumeration).
        private func usableStorageIDs() async -> [UInt32] {
            var candidates: [UInt32] = []
            candidates += await storageIDList(via: .getVendorStorageIDs)
            candidates += await storageIDList(via: .getStorageIDs)
            var seen = Set<UInt32>()
            return candidates.filter { $0 != 0 && $0 != 0xFFFF_FFFF && seen.insert($0).inserted }
        }

        // MARK: - Media object browsing (Media page) - [ZR · verify-on-HW]

        /// One movie object discovered on a camera card.
        public struct CameraClip: Sendable, Equatable {
            /// Nikon session storage i d.
            public let storageID: UInt32
            /// Nikon session handle.
            public let handle: UInt32
            /// Nikon session info.
            public let info: PTPObjectInfo
        }

        /// Lists media object handles across all card slots without per-object `GetObjectInfo` calls.
        public func listMediaObjectHandles() async -> [MediaObjectHandle] {
            let storageIDs = await usableStorageIDs()
            var handles: [MediaObjectHandle] = []
            for storageID in storageIDs {
                if Task.isCancelled { break }
                let objectHandles = (try? await getObjectHandles(storageID: storageID)) ?? []
                for handle in objectHandles {
                    handles.append(MediaObjectHandle(storageID: storageID, handle: handle))
                }
            }
            mediaLogger.info(
                "listMediaObjectHandles: \(handles.count, privacy: .public) handle(s) across \(storageIDs.count, privacy: .public) slot(s)"
            )
            return handles
        }

        /// Typed snapshot for source reconciliation. Uses the same vendor/standard storage
        /// queries and one unfiltered handle query per storage as the legacy method above.
        /// A refused, malformed or failed card is distinct from an acknowledged empty card.
        public func mediaHandleSnapshot(
            admit: @escaping @Sendable () async throws -> Void
        ) async throws -> NikonMediaHandleSnapshot {
            let vendor = try await mediaStorageIDs(.getVendorStorageIDs, admit: admit)
            let standard = try await mediaStorageIDs(.getStorageIDs, admit: admit)
            var seen: Set<UInt32> = []
            let ids = (vendor.ids + standard.ids).filter {
                $0 != 0 && $0 != 0xFFFF_FFFF && seen.insert($0).inserted
            }
            var handles: [MediaObjectHandle] = []
            var authoritative: Set<UInt32> = []
            var failed: Set<UInt32> = []
            for storageID in ids {
                try await admit()
                let result: PTPIPTransactionResult
                do {
                    result = try await transact(
                        operationCode: .getObjectHandles,
                        parameters: [storageID, 0, 0], dataPhase: .dataIn)
                } catch {
                    try await admit()
                    try Task.checkCancellation()
                    failed.insert(storageID)
                    continue
                }
                try await admit()
                guard result.operationResponse.responseCode == .ok, result.data.count >= 4,
                    UInt64(ByteCoding.readUInt32LE(Array(result.data), at: 0))
                        <= UInt64((result.data.count - 4) / 4)
                else {
                    failed.insert(storageID)
                    continue
                }
                authoritative.insert(storageID)
                handles.append(
                    contentsOf: PTPStorageIDs.parse(Array(result.data)).map {
                        MediaObjectHandle(storageID: storageID, handle: $0)
                    })
            }
            return .init(
                handles: handles, authoritativeStorages: authoritative,
                failedStorages: failed,
                storageListAuthoritative: (vendor.accepted || standard.accepted) && !vendor.failed
                    && !standard.failed)
        }

        private func mediaStorageIDs(
            _ operation: PTPOperationCode, admit: @escaping @Sendable () async throws -> Void
        ) async throws
            -> (ids: [UInt32], accepted: Bool, failed: Bool)
        {
            try await admit()
            let result: PTPIPTransactionResult
            do { result = try await transact(operationCode: operation, dataPhase: .dataIn) } catch {
                try await admit()
                try Task.checkCancellation()
                return ([], false, true)
            }
            try await admit()
            guard result.operationResponse.responseCode == .ok else { return ([], false, false) }
            guard result.data.count >= 4,
                UInt64(ByteCoding.readUInt32LE(Array(result.data), at: 0))
                    <= UInt64((result.data.count - 4) / 4)
            else { return ([], false, true) }
            return (PTPStorageIDs.parse(Array(result.data)), true, false)
        }

        private func admittedMediaStorageIDs(
            admit: @escaping @Sendable () async throws -> Void, requireComplete: Bool = false
        ) async throws -> [UInt32] {
            let vendor = try await mediaStorageIDs(.getVendorStorageIDs, admit: admit)
            let standard = try await mediaStorageIDs(.getStorageIDs, admit: admit)
            if requireComplete
                && (vendor.failed || standard.failed || (!vendor.accepted && !standard.accepted))
            {
                throw MediaServiceError.unavailable
            }
            var seen: Set<UInt32> = []
            return (vendor.ids + standard.ids).filter {
                $0 != 0 && $0 != 0xFFFF_FFFF && seen.insert($0).inserted
            }
        }

        /// Source-qualified storage observations using the donor's exact best-effort reads.
        public func mediaStorageRecords(
            admit: @escaping @Sendable () async throws -> Void
        ) async throws -> [NikonMediaStorageRecord] {
            let ids = try await admittedMediaStorageIDs(admit: admit)
            var records: [NikonMediaStorageRecord] = []
            for id in ids {
                try await admit()
                let result: PTPIPTransactionResult
                do {
                    result = try await transact(
                        operationCode: .getStorageInfo, parameters: [id], dataPhase: .dataIn)
                } catch {
                    try await admit()
                    try Task.checkCancellation()
                    continue
                }
                try await admit()
                if result.operationResponse.responseCode == .ok,
                    let info = PTPStorageInfo(Array(result.data))
                {
                    records.append(.init(id: id, info: info))
                }
            }
            return records
        }

        /// Per-command admitted format listing. Legacy callers retain the original method.
        public func mediaFilteredHandles(
            formats: [UInt32], admit: @escaping @Sendable () async throws -> Void
        ) async throws -> [MediaObjectHandle] {
            let ids = try await admittedMediaStorageIDs(admit: admit, requireComplete: true)
            var records: [MediaObjectHandle] = []
            for id in ids {
                for format in formats {
                    try await admit()
                    let handles = try await getObjectHandles(storageID: id, format: format)
                    try await admit()
                    records.append(contentsOf: handles.map { .init(storageID: id, handle: $0) })
                }
            }
            return records
        }

        /// Lists media object handles limited to the given PTP object formats - one
        /// `GetObjectHandles(storage, format)` per pair. Unlike the unfiltered variant this
        /// **throws** on rejection (e.g. `Specification_By_Format_Unsupported`), so the caller can
        /// fall back to the full listing instead of mistaking "camera refused the filter" for
        /// "no such clips". [ZR · verify-on-HW]
        public func listMediaObjectHandles(formats: [UInt32]) async throws -> [MediaObjectHandle] {
            let storageIDs = await usableStorageIDs()
            var handles: [MediaObjectHandle] = []
            for storageID in storageIDs {
                for format in formats {
                    try Task.checkCancellation()
                    let objectHandles = try await getObjectHandles(
                        storageID: storageID, format: format)
                    for handle in objectHandles {
                        handles.append(MediaObjectHandle(storageID: storageID, handle: handle))
                    }
                }
            }
            mediaLogger.info(
                "listMediaObjectHandles(formats: \(formats.count, privacy: .public)) → \(handles.count, privacy: .public) handle(s)"
            )
            return handles
        }

        /// Fetches metadata for one media object - `GetObjectInfo` plus media-library filtering.
        public func fetchMediaClip(handle: UInt32, storageID: UInt32) async -> CameraClip? {
            guard let info = try? await getObjectInfo(handle: handle),
                info.isMediaLibraryObject
            else { return nil }
            return CameraClip(storageID: storageID, handle: handle, info: info)
        }

        /// Streams media objects as discovered across all card slots: usable storage IDs →
        /// `GetObjectHandles` → `GetObjectInfo`, yielding playable proxies (MP4/MOV), stills, and R3D
        /// masters for resolution pairing.
        ///
        /// Handles arrive per volume in one round-trip, but each object needs its own `GetObjectInfo`
        /// (metadata only). Yields incrementally so the UI refreshes per clip; serial round-trips
        /// through the transaction gate. Once the ZR's movie object-format code is hardware-confirmed,
        /// pass it as the `GetObjectHandles` `format` filter to skip per-still `GetObjectInfo` calls.
        /// [ZR · verify-on-HW]
        public func streamClips() -> AsyncStream<CameraClip> {
            AsyncStream { continuation in
                let task = Task {
                    let storageIDs = await usableStorageIDs()
                    guard !storageIDs.isEmpty else {
                        mediaLogger.error("streamClips: no usable storage IDs")
                        continuation.finish()
                        return
                    }
                    var clipCount = 0
                    let yieldStride = 16
                    for storageID in storageIDs {
                        if Task.isCancelled { break }
                        let handles = (try? await getObjectHandles(storageID: storageID)) ?? []
                        for (index, handle) in handles.enumerated() {
                            if Task.isCancelled { break }
                            guard let info = try? await getObjectInfo(handle: handle),
                                info.isMediaLibraryObject
                            else { continue }
                            let clip = CameraClip(storageID: storageID, handle: handle, info: info)
                            clipCount += 1
                            continuation.yield(clip)
                            if index % yieldStride == yieldStride - 1 {
                                await Task.yield()
                            }
                        }
                    }
                    mediaLogger.info(
                        "streamClips: \(clipCount, privacy: .public) media object(s) across \(storageIDs.count, privacy: .public) slot(s)"
                    )
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }

        /// Collects all movie clips from `streamClips()` - convenience when incremental delivery is not
        /// needed.
        public func listClips() async throws -> [CameraClip] {
            var clips: [CameraClip] = []
            for await clip in streamClips() { clips.append(clip) }
            return clips
        }

        /// Lists object handles on a storage volume - `GetObjectHandles` (0x1007). `format` filters by
        /// object-format code (0 = all formats); `association` scopes to a folder (0 = all). A
        /// GetObjectHandles dataset is a PTP UINT32 array - byte-identical to a StorageID array - so it
        /// decodes with `PTPStorageIDs.parse`. Wire behaviour is unverified - [ZR · verify-on-HW].
        public func getObjectHandles(
            storageID: UInt32,
            format: UInt32 = 0,
            association: UInt32 = 0
        ) async throws -> [UInt32] {
            let result = try await transact(
                operationCode: .getObjectHandles,
                parameters: [storageID, format, association],
                dataPhase: .dataIn
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .getObjectHandles, result.operationResponse.responseCode)
            }
            let handles = PTPStorageIDs.parse(Array(result.data))
            mediaLogger.info(
                "GetObjectHandles(0x\(String(format: "%08X", storageID), privacy: .public)) → \(handles.count, privacy: .public) handles"
            )
            return handles
        }

        /// Reads one object's metadata - `GetObjectInfo` (0x1008), decoded by `PTPObjectInfo`.
        /// [ZR · verify-on-HW]
        public func getObjectInfo(handle: UInt32) async throws -> PTPObjectInfo {
            let result = try await transact(
                operationCode: .getObjectInfo,
                parameters: [handle],
                dataPhase: .dataIn
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .getObjectInfo, result.operationResponse.responseCode)
            }
            return try PTPObjectInfo(result.data)
        }

        /// Reads the camera's embedded thumbnail for one object - `GetThumb` (0x100A). Returns nil when
        /// the camera reports no thumbnail (e.g. `NoThumbnailPresent`). [ZR · verify-on-HW]
        public func getThumb(handle: UInt32) async throws -> Data? {
            let result = try await transact(
                operationCode: .getThumb,
                parameters: [handle],
                dataPhase: .dataIn
            )
            guard result.operationResponse.responseCode == .ok else { return nil }
            return result.data.isEmpty ? nil : result.data
        }

        /// The camera's thumbnail for one object, tagged with the still's own EXIF orientation
        /// so a portrait shot draws upright (`GetThumb`, then for a JPEG or RAW whose thumbnail
        /// states none, one ``NikonThumbnailOrientation/headLength`` `GetPartialObject` of the
        /// still's head). Nil when the camera reports no thumbnail. [ZR · verify-on-HW]
        public func getUprightThumb(handle: UInt32, filename: String) async throws -> Data? {
            try await NikonThumbnailOrientation.uprightThumbnail(
                filename: filename,
                readThumbnail: { try await self.getThumb(handle: handle) },
                readHead: { length in
                    try await self.getPartialObject(handle: handle, offset: 0, length: length)
                })
        }

        /// Reads a byte range of one object - `GetPartialObject` (0x101B): p1=handle, p2=offset,
        /// p3=maxBytes. Offset/length are 32-bit here; clips ≥ 4 GiB need NIKON `GetPartialObjectEx`
        /// 0x9431 (64-bit). Returns the chunk (may be shorter than `length` at end-of-object).
        /// [ZR · verify-on-HW]
        public func getPartialObject(handle: UInt32, offset: UInt32, length: UInt32) async throws
            -> Data
        {
            let result = try await transact(
                operationCode: .getPartialObject,
                parameters: [handle, offset, length],
                dataPhase: .dataIn
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .getPartialObject, result.operationResponse.responseCode)
            }
            return result.data
        }

        /// Resolves a reserved UINT32 object-size sentinel using the body's advertised operation.
        /// Other reported values pass through unchanged; callers must reject unknown zero extents.
        /// Unadvertised operations and unresolved query results are refused rather than guessed.
        /// The extended size operation remains hardware-unverified on ZR. [VERIFY-ON-HW]
        public func resolvedObjectSize(handle: UInt32, reportedSize: UInt64) async throws -> UInt64
        {
            guard reportedSize == UInt64(UInt32.max) else { return reportedSize }
            guard operationPolicy.supports(.getObjectSize) else {
                throw PTPObjectTransferError.objectSizeResolutionUnsupported
            }
            let result = try await transact(
                operationCode: .getObjectSize, parameters: [handle], dataPhase: .dataIn)
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .getObjectSize, result.operationResponse.responseCode)
            }
            let size = try PTPObjectSize(data: result.data).bytes
            guard size > 0, size != UInt64(UInt32.max) else {
                throw PTPObjectTransferError.unresolvedObjectSize(reportedBytes: size)
            }
            return size
        }

        /// Executes an existing bounded UInt64 request on this session's serialized transport.
        /// Extended requests require the connected body's advertised operation; no policy fallback.
        /// The extended read wire layout remains hardware-unverified on ZR. [VERIFY-ON-HW]
        public func getPartialObject(_ request: PTPPartialObjectRequest) async throws -> Data {
            if request.operationCode == .getPartialObjectEx,
                !operationPolicy.supports(.getPartialObjectEx)
            {
                throw PTPObjectTransferError.extendedReadUnsupported(totalBytes: request.endOffset)
            }
            let result = try await transact(
                operationCode: request.operationCode,
                parameters: request.parameters, dataPhase: .dataIn)
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    request.operationCode, result.operationResponse.responseCode)
            }
            return result.data
        }

        /// The object star-rating property (UINT16). Values 0/1/25/50/75/100 == Off…★★★★★;
        /// anything else rounds down to the nearest step. RAW stills don't carry it - a pair's
        /// JPEG/HEIF side does. [verify-on-HW]
        private static let ratingObjectPropCode: UInt32 = 0xDC8A

        /// Deletes one object from the card. Protected objects are refused by the body, and the
        /// release stays locked until the deletion completes. [verify-on-HW]
        public func deleteObject(handle: UInt32) async throws {
            let result = try await transact(
                operationCode: .deleteObject,
                parameters: [handle],
                dataPhase: .noDataOrDataIn
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .deleteObject, result.operationResponse.responseCode)
            }
        }

        /// Reads one object's star rating (raw property value, not stars).
        public func objectRating(handle: UInt32) async throws -> UInt16 {
            let result = try await transact(
                operationCode: .getObjectPropValue,
                parameters: [handle, Self.ratingObjectPropCode],
                dataPhase: .dataIn
            )
            guard result.operationResponse.responseCode == .ok, result.data.count >= 2 else {
                throw NativeCameraSessionError.operationRejected(
                    .getObjectPropValue, result.operationResponse.responseCode)
            }
            return UInt16(result.data[0]) | (UInt16(result.data[1]) << 8)
        }

        /// Writes one object's star rating (raw property value).
        public func setObjectRating(handle: UInt32, value: UInt16) async throws {
            let result = try await transact(
                operationCode: .setObjectPropValue,
                parameters: [handle, Self.ratingObjectPropCode],
                dataPhase: .dataOut,
                dataOut: Data([UInt8(value & 0xFF), UInt8(value >> 8)])
            )
            guard result.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.objectRatingRejected(
                    response: result.operationResponse.responseCode,
                    rawCode: result.operationResponse.rawResponseCode)
            }
        }

        /// Lightweight keep-alive: a side-effect-free `DeviceReady` through the transaction gate (so it
        /// can't interleave with other PTP traffic), keeping an idle command channel warm - e.g. live
        /// view paused in command mode - so Wi-Fi / iPhone-hotspot NAT doesn't drop the TCP session.
        /// Still a full PTP round-trip (a `Device_Busy` reply counts as a live channel) but, unlike
        /// `GetDeviceInfo`, the camera sends no multi-KB blob - a shorter radio-awake window per ping.
        /// Throws if the channel is already dead, so the caller can log it.
        public func sendKeepAlive() async throws {
            let result = try await transact(operationCode: .deviceReady)
            recordCommandRoundTrip(result)
        }

        private func openAndIdentify(
            requestPairing: Bool,
            onPairingChallenge: NativePairingChallengeHandler?,
            onStage: (@Sendable (String) -> Void)? = nil,
            onConnectTrace: (@Sendable (String) -> Void)? = nil
        ) async throws -> NativeCameraSession {
            // The first USB command can wait behind enumeration. Only a completed PTP
            // refusal permits an OpenSession fallback. A native error or unresolved probe
            // ends this attempt without placing another command on the device.
            let isUSB = transport.kind == .usb
            var gatePolicy = ZCameraOperationPolicy(operations: [])
            var usbIccSessionProven = false
            if isUSB {
                // ICC already opened the PTP session in `USBCameraTransport.open`. GetDeviceInfo
                // with auto-assigned TIDs is a normal in-session command; TID 0 is reserved for
                // OpenSession and desyncs a session ICC already holds (#254 ZR handshake).
                onStage?("capability probe")
                let probe = try await transact(operationCode: .getDeviceInfo, dataPhase: .dataIn)
                if probe.operationResponse.responseCode == .ok {
                    usbIccSessionProven = true
                    if let probedInfo = try? PTPDeviceInfo(data: probe.data) {
                        gatePolicy = ZCameraOperationPolicy(deviceInfo: probedInfo)
                    }
                }
            }

            if !usbIccSessionProven {
                onStage?("first command (OpenSession)")
                let open = try await transact(
                    operationCode: .openSession,
                    transactionID: 0,
                    parameters: [1]
                )
                // `Session_Already_Open` is success: over USB, ImageCaptureCore opens the PTP
                // session itself before handing the device to the app. [VERIFY-ON-HW] on the ZR.
                switch NikonOpenSessionAnswer(open.operationResponse) {
                case .opened: break
                case .recording: throw NativeCameraSessionError.cameraRecording
                case .rejected(let response):
                    throw NativeCameraSessionError.operationRejected(.openSession, response)
                }
            } else {
                establishmentSummary += "openSession=icc "
            }

            // DeviceInfo before pairing or the app-control switch, because both must be gated
            // on what this body actually advertises. Sending gen-3 operations at a gen-1 body isn't a
            // harmless rejection - a Z 5 polled with a pairing op it never implemented put a wireless
            // error on its own screen while the app spun (#292). GetDeviceInfo itself is the one
            // operation every generation answers from a fresh session. Best-effort: a failed fetch
            // yields an unknown policy, then a gen-1 handshake/USB name (#348) takes the property
            // app-mode path instead of pairing. [verify-on-HW: Z 5 / Z 6 over camera AP; ZR unpaired
            // first-connect still reaches the PIN]
            if !gatePolicy.isKnown, !usbIccSessionProven {
                onStage?("capability probe")
                if let probe = try await optionalHandshakeRead(.getDeviceInfo),
                    probe.operationResponse.responseCode == .ok,
                    let probedInfo = try? PTPDeviceInfo(data: probe.data)
                {
                    gatePolicy = ZCameraOperationPolicy(deviceInfo: probedInfo)
                }
            }
            let probedKnown = gatePolicy.isKnown
            gatePolicy = gatePolicy.resolvingUnknown(cameraName: cameraName)
            establishmentSummary += "gateOps=\(gatePolicy.isKnown ? "known" : "unknown") "
            if !probedKnown, gatePolicy.isKnown {
                establishmentSummary += "gateFallback=gen1-name "
            }
            if let line = ConnectAttemptDiagnostic.line(
                event: "connect.gate",
                cameraName: cameraName,
                facts: [
                    "ops": probedKnown ? "known" : "unknown",
                    "fallback": (!probedKnown && gatePolicy.isKnown) ? "gen1-name" : "none",
                    "pairing": ConnectAttemptDiagnostic.pairingDecision(
                        policy: gatePolicy, isUSB: isUSB, requestPairing: requestPairing),
                    "transport": isUSB ? "usb" : "ptpIP",
                ]
            ) {
                onConnectTrace?(line)
            }

            // USB has no pairing surface: GetPairingInfo/ConfirmPairing are absent from the camera's
            // USB OperationsSupported, so polling them only times the connect out - the cable itself is
            // the trust boundary. [verify-on-HW: ZR over USB-C] Gen-1 bodies have no pairing surface
            // over the network either; joining their access point is the trust boundary there.
            if requestPairing, !isUSB, gatePolicy.supportsPairing {
                onStage?("pairing")
                try await completePairing(onPairingChallenge: onPairingChallenge)
            } else {
                establishmentSummary +=
                    isUSB
                    ? "pairing=usb "
                    : (gatePolicy.supportsPairing ? "pairing=skipped " : "pairing=unadvertised ")
            }
            onStage?("app-control switch")
            var appModeResponse = try await enableCameraControl(policy: gatePolicy)
            if isUSB, appModeResponse != .ok {
                // Over USB the ZR boots into PC-camera mode and denies the vendor app-control switch
                // that Wi-Fi sessions get for free. Remote mode is accepted and unlocks control, though
                // the camera body stays on its "Connected to computer" screen.
                // [verify-on-HW: ZR over USB-C, 2026-07-17 - connects, streams, full metadata]
                onStage?("remote-mode fallback")
                let remote = try await transact(operationCode: .changeCameraMode, parameters: [1])
                let remoteResponse = remote.operationResponse.responseCode
                establishmentSummary +=
                    "remoteMode=0x\(String(remoteResponse.rawValue, radix: 16)) "
                if remoteResponse == .ok { appModeResponse = .ok }
            }
            if !requestPairing {
                guard
                    PTPIPSavedProfileProbePolicy.resolve(
                        applicationModeResponse: appModeResponse
                    ) == .accepted
                else {
                    throw NativeCameraSessionError.savedProfileRequired
                }
            }

            onStage?("device info")
            let infoResult = try await transact(operationCode: .getDeviceInfo, dataPhase: .dataIn)
            guard infoResult.operationResponse.responseCode == .ok else {
                throw NativeCameraSessionError.operationRejected(
                    .getDeviceInfo,
                    infoResult.operationResponse.responseCode
                )
            }
            let info = try PTPDeviceInfo(data: infoResult.data)
            let policy = ZCameraOperationPolicy(deviceInfo: info)

            // Vendor properties are advertised only through vendor-code discovery, never in
            // DeviceInfo. Best-effort: a failed or garbled fetch leaves the list empty, which
            // downgrades poll gating to "poll everything" rather than skipping anything.
            onStage?("vendor codes")
            var vendorProperties: Set<UInt32> = []
            if let discovery = policy.vendorCodeDiscoveryOperation, policy.supports(discovery) {
                let parameters: [UInt32] =
                    discovery == .getVendorCodes
                    ? [ZCameraOperationPolicy.vendorCodesPropertyListParameter] : []
                if let result = try await optionalHandshakeRead(discovery, parameters: parameters),
                    result.operationResponse.responseCode == .ok
                {
                    vendorProperties = PTPVendorPropertyCodeList.decode(
                        result.data, fourByteCodes: discovery == .getVendorCodes)
                }
            }

            let updatedIdentity = NativeCameraIdentity(
                host: host,
                cameraName: cameraName ?? info.model,
                manufacturer: info.manufacturer,
                model: info.model,
                deviceVersion: info.deviceVersion,
                serialNumber: info.serialNumber,
                establishmentSummary: establishmentSummary.trimmingCharacters(in: .whitespaces)
            )
            return NativeCameraSession(
                host: host,
                transport: transport,
                events: events,
                cameraName: cameraName,
                establishmentSummary: establishmentSummary.trimmingCharacters(in: .whitespaces),
                identity: updatedIdentity,
                operationPolicy: policy,
                propertiesSupported: info.propertiesSupported,
                vendorPropertiesSupported: vendorProperties,
                connectTrace: onConnectTrace,
                onLiveViewObject: onLiveViewObject
            )
        }

        /// An unsupported optional dataset can be omitted. An incomplete transaction
        /// cannot be ignored, even if it is the very last vendor discovery operation.
        private func optionalHandshakeRead(
            _ operation: PTPOperationCode, parameters: [UInt32] = []
        ) async throws -> PTPIPTransactionResult? {
            do {
                return try await transact(
                    operationCode: operation, parameters: parameters, dataPhase: .dataIn)
            } catch {
                if error is CancellationError || NativeCameraSessionError.isLinkFailure(error)
                    || usbHandshake != nil
                {
                    throw error
                }
                return nil
            }
        }

        private func completePairing(onPairingChallenge: NativePairingChallengeHandler?)
            async throws
        {
            let challenge = try await waitForPairingChallenge()

            if let onPairingChallenge {
                let accepted = await onPairingChallenge(challenge)
                guard accepted else { throw NativeCameraSessionError.pairingRejected }
            }

            do {
                let confirm = try await transact(
                    operationCode: .confirmPairing,
                    parameters: [PTPIPSessionScript.pairingConfirmValue]
                )
                establishmentSummary +=
                    "pairConfirm=0x\(String(confirm.operationResponse.responseCode.rawValue, radix: 16)) "
                guard confirm.operationResponse.responseCode == .ok else {
                    throw NativeCameraSessionError.operationRejected(
                        .confirmPairing,
                        confirm.operationResponse.responseCode
                    )
                }
            } catch {
                establishmentSummary += "pairConfirm=err "
                throw error
            }
        }

        private func waitForPairingChallenge() async throws -> PTPIPPairingChallenge {
            var lastError: Error?
            for attempt in 1...10 {
                do {
                    let pairInfo = try await transact(
                        operationCode: .getPairingInfo,
                        dataPhase: .dataIn
                    )
                    let responseHex = String(
                        pairInfo.operationResponse.responseCode.rawValue, radix: 16)
                    establishmentSummary += "pairInfo\(attempt)=0x\(responseHex) "
                    let result = PTPIPPairingInfoPolicy.resolve(
                        response: pairInfo.operationResponse.responseCode,
                        byteCount: pairInfo.data.count
                    )
                    connectionLogger.debug(
                        "pairInfo poll=\(attempt, privacy: .public) response=0x\(responseHex, privacy: .public) bytes=\(pairInfo.data.count, privacy: .public) result=\(String(describing: result), privacy: .public)"
                    )
                    if result == .promptUser {
                        let parsedChallenge = PTPIPPairingChallenge(
                            data: pairInfo.data,
                            cameraName: cameraName
                        )
                        establishmentSummary += "pairData=redacted "
                        connectionLogger.debug(
                            "pairing challenge found pin=*** bytes=\(pairInfo.data.count, privacy: .public)"
                        )
                        return parsedChallenge
                    }
                } catch {
                    lastError = error
                    establishmentSummary += "pairInfo\(attempt)=err "
                    connectionLogger.debug(
                        "pairInfo poll=\(attempt, privacy: .public) error=\(error.localizedDescription, privacy: .private(mask: .hash))"
                    )
                }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            if let lastError {
                establishmentSummary += "pairInfoLastError=\(lastError.localizedDescription) "
            }
            connectionLogger.notice("pairing challenge unavailable after 10 polls")
            throw NativeCameraSessionError.pairingChallengeUnavailable
        }

        private func enableCameraControl(policy: ZCameraOperationPolicy) async throws
            -> PTPResponseCode
        {
            let appModeResponse: PTPResponseCode
            if policy.appModeViaOperation {
                let appMode = try await transact(
                    operationCode: .changeApplicationMode, parameters: [1])
                appModeResponse = appMode.operationResponse.responseCode
            } else {
                // Gen 1 enters app control by a WRITE of 1 to the ApplicationMode property - the
                // ChangeApplicationMode operation does not exist there, and sending it is part of what
                // broke the Z 5 connect (#292). UINT8, 1 = on. [verify-on-HW: Z 5 over camera AP]
                let write = try await transact(
                    operationCode: .setDevicePropValue,
                    parameters: [PTPPropertyCode.applicationMode.rawValue],
                    dataPhase: .dataOut,
                    dataOut: Data([1])
                )
                appModeResponse = write.operationResponse.responseCode
            }
            establishmentSummary += "appMode=0x\(String(appModeResponse.rawValue, radix: 16)) "

            // MovieRecProhibitionCondition is no longer read here: the spec leaves its value
            // unfixed until live view runs, so `startLiveView` reads it then.
            return appModeResponse
        }

        /// Writes one live-view byte; the body's answer, or `nil` when the link failed.
        @discardableResult
        private func setLiveViewByte(label: String, property: PTPPropertyCode, value: UInt8) async
            -> PTPResponseCode?
        {
            // 2-byte (≤0xFFFF) props use the standard PIMA op; only 4-byte extended codes need Ex.
            let op: PTPOperationCode =
                property.rawValue <= 0xFFFF ? .setDevicePropValue : .setDevicePropValueEx
            do {
                let result = try await transact(
                    operationCode: op,
                    parameters: [property.rawValue],
                    dataPhase: .dataOut,
                    dataOut: Data([value])
                )
                let code = result.operationResponse.responseCode
                establishmentSummary += "\(label)=0x\(String(code.rawValue, radix: 16)) "
                return code
            } catch {
                establishmentSummary += "\(label)=err "
                return nil
            }
        }

        /// Default whole-transaction deadline for command transactions. A healthy command completes in
        /// well under a second; this is the backstop that stops a wedged or byte-dribbling camera from
        /// holding the transport's transaction gate - and thus blocking record-stop, AF, and every
        /// other command - indefinitely.
        private static let commandTransactionTimeout: Duration = .seconds(15)

        private func transact(
            operationCode: PTPOperationCode,
            transactionID explicitTransactionID: UInt32? = nil,
            parameters: [UInt32] = [],
            dataPhase: PTPDataPhase = .noDataOrDataIn,
            dataOut: Data? = nil,
            deadline: Duration? = commandTransactionTimeout,
            admission: NikonCommandAdmission? = nil
        ) async throws -> PTPIPTransactionResult {
            let deadline = try usbHandshake?.remaining() ?? deadline
            if let admission {
                try admission.require(owner: commandOwner)
                return try await transport.executeTransaction(
                    operationCode: operationCode, transactionID: explicitTransactionID,
                    parameters: parameters, dataPhase: dataPhase, dataOut: dataOut,
                    deadline: deadline, admission: admission)
            }
            return try await transport.executeTransaction(
                operationCode: operationCode,
                transactionID: explicitTransactionID,
                parameters: parameters,
                dataPhase: dataPhase,
                dataOut: dataOut,
                deadline: deadline
            )
        }
    }
#endif
