#if os(iOS)

    import Foundation
    import ImageCaptureCore
    import os

    private let usbLogger = Logger(
        subsystem: "OpenCineNikon",
        category: "camera-usb"
    )

    /// Enumerates USB-attached PTP cameras via ImageCaptureCore's `ICDeviceBrowser` and vends the
    /// live `ICCameraDevice` for a discovered host key. The discovery loop polls `attachedCameras()`,
    /// so plugging a camera in surfaces it on the next pass (effectively instantly).
    // SAFETY: `@unchecked Sendable`; `devices` and `authorizationStatus` are guarded by `lock`
    // (`NSLock`); ICDeviceBrowser delegate callbacks and readers never touch them off it.
    /// Delegate for the attach-time pre-warm window, before a transport adopts the device: absorbs the
    /// required callbacks and vetoes ICC's proactive per-item thumbnail/metadata fetches (the default
    /// with no veto is to request both for EVERY item during cataloging; the bulk of a full card's
    /// connect delay). The transport repeats the vetoes once it takes the delegate over.
    private final class USBPrewarmDelegate: NSObject, ICCameraDeviceDelegate, @unchecked Sendable {
        func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
            USBCameraDeviceBrowser.shared.completed(.open, device: device, error: error)
        }
        func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
            USBCameraDeviceBrowser.shared.completed(.close, device: device, error: error)
        }
        func didRemove(_ device: ICDevice) {}
        func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
        func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
        func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
        func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
        func cameraDevice(
            _ camera: ICCameraDevice,
            didReceiveThumbnail thumbnail: CGImage?,
            for item: ICCameraItem,
            error: (any Error)?
        ) {}
        func cameraDevice(
            _ camera: ICCameraDevice,
            didReceiveMetadata metadata: [AnyHashable: Any]?,
            for item: ICCameraItem,
            error: (any Error)?
        ) {}
        func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
        func cameraDevice(
            _ camera: ICCameraDevice, didCompleteDeleteFilesWithError error: (any Error)?
        ) {}
        func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
        func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
        func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
        func cameraDevice(_ camera: ICCameraDevice, shouldGetThumbnailOf item: ICCameraItem) -> Bool
        {
            false
        }
        func cameraDevice(_ camera: ICCameraDevice, shouldGetMetadataOf item: ICCameraItem) -> Bool
        {
            false
        }
    }

    /// The phone's physical connector, for USB-path guidance. Lightning iPhones can only host
    /// USB cameras through Apple's Lightning-to-USB camera adapter; a USB-C-to-Lightning cable
    /// wires the phone as the *device* end, so a camera plugged through one never enumerates.
    public enum DeviceUSBConnector: Sendable {
        case usbC
        case lightning

        public static let current: DeviceUSBConnector = {
            var systemInfo = utsname()
            uname(&systemInfo)
            let machine = withUnsafeBytes(of: &systemInfo.machine) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            return connector(forModel: machine)
        }()

        /// iPhones up through `iPhone14,*` are Lightning, as are the iPhone 14 Pro pair
        /// (`iPhone15,2` / `iPhone15,3`); everything newer; and every non-iPhone, including
        /// the simulator; reads as USB-C.
        public static func connector(forModel model: String) -> DeviceUSBConnector {
            guard model.hasPrefix("iPhone") else { return .usbC }
            let digits = model.dropFirst("iPhone".count).prefix(while: { $0 != "," })
            guard let major = Int(digits) else { return .usbC }
            if major <= 14 { return .lightning }
            if major == 15 {
                return (model == "iPhone15,2" || model == "iPhone15,3") ? .lightning : .usbC
            }
            return .usbC
        }
    }

    /// A USB camera browser milestone, for the app's diagnostics.
    public enum USBCameraBrowserEvent: Sendable {
        case authorizationGranted
        case authorizationDenied
        case cameraAttached
        case cameraDetached
    }

    public final class USBCameraDeviceBrowser: NSObject, ICDeviceBrowserDelegate,
        @unchecked Sendable
    {
        public static let shared = USBCameraDeviceBrowser()

        private let browser = ICDeviceBrowser()
        private let prewarmDelegate = USBPrewarmDelegate()
        private let lock = NSLock()
        private var devices: [ICCameraDevice] = []
        fileprivate enum SessionChange { case open, close }

        /// One attachment owns the ICC delegate, native request and session transitions.
        /// Host keys can be reused after a detach, so callbacks use device object identity.
        private final class Attachment {
            let commands = USBDeviceCommandOwner()
            weak var transport: USBCameraTransport?
            var changing: SessionChange?
            var requestedBy: UUID?
        }
        private var attachments: [ObjectIdentifier: Attachment] = [:]
        private var isStarted = false
        private var authorizationStatus: ICAuthorizationStatus = .notDetermined

        /// Starts device browsing, requesting camera-control authorization first when it has not been
        /// determined yet. Idempotent. Must be called after first render; requesting the ICC
        /// authorization too early in launch is a known hang.
        public func start() {
            lock.lock()
            let alreadyStarted = isStarted
            isStarted = true
            lock.unlock()
            guard !alreadyStarted else { return }

            browser.delegate = self
            // LOCAL cameras only, explicitly: this browser runs for the whole app lifetime, and an
            // unconstrained mask lets ImageCaptureCore also browse SHARED/NETWORK devices; a
            // continuous mDNS presence on the same radio the live feed rides.
            browser.browsedDeviceTypeMask =
                ICDeviceTypeMask(
                    rawValue: ICDeviceTypeMask.camera.rawValue
                        | ICDeviceLocationTypeMask.local.rawValue
                ) ?? .camera
            let status = browser.controlAuthorizationStatus
            setAuthorizationStatus(status)
            if status == .notDetermined {
                browser.requestControlAuthorization { [weak self] granted in
                    guard let self else { return }
                    self.setAuthorizationStatus(granted)
                    usbLogger.info(
                        "USB control authorization resolved: \(granted.rawValue, privacy: .public)")
                    self.onEvent?(
                        granted == .authorized ? .authorizationGranted : .authorizationDenied)
                    self.browser.start()
                }
            } else {
                browser.start()
            }
        }

        /// Fires on every attach/detach so the camera list can react NOW instead of on the next
        /// discovery cycle; the loop backs off to 30 s once a camera is found, which left a
        /// pulled cable reading green for that whole window. Assigned once by the model.
        public var onDeviceListChanged: (@Sendable () -> Void)? {
            get { lock.withLock { deviceListChangedCallback } }
            set { lock.withLock { deviceListChangedCallback = newValue } }
        }
        private var deviceListChangedCallback: (@Sendable () -> Void)?

        /// Authorization, attach and detach milestones for the app's diagnostics journal, called on
        /// ImageCaptureCore's callback thread. Assigned once by the app at launch.
        public var onEvent: (@Sendable (USBCameraBrowserEvent) -> Void)? {
            get { lock.withLock { eventCallback } }
            set { lock.withLock { eventCallback = newValue } }
        }
        private var eventCallback: (@Sendable (USBCameraBrowserEvent) -> Void)?

        /// Whether iOS has denied camera-control access (drives the permission-recovery copy).
        public var isControlAuthorizationDenied: Bool {
            lock.lock()
            defer { lock.unlock() }
            return authorizationStatus == .denied || authorizationStatus == .restricted
        }

        /// Snapshot of currently attached USB cameras as discovery entries.
        public func attachedCameras() -> [DiscoveredCamera] {
            currentDevices().map { device in
                DiscoveredCamera(
                    ip: Self.hostKey(for: device),
                    name: device.name,
                    source: .usb
                )
            }
        }

        /// Resolves the live device for a `usb:<device-id>` host key, if it is still attached.
        public func device(forHostKey hostKey: String) -> ICCameraDevice? {
            guard let normalized = PTPIPPairedHosts.normalizedHost(hostKey) else { return nil }
            return currentDevices().first {
                PTPIPPairedHosts.normalizedHost(Self.hostKey(for: $0)) == normalized
            }
        }

        /// Stable `usb:<device-id>` host key for a device; the saved-record identity for USB cameras.
        /// Prefers ICC's device UUID (the only stable identifier ICC exposes on iOS), falling back to
        /// the device name.
        public static func hostKey(for device: ICDevice) -> String {
            let identifier = device.uuidString ?? device.name ?? "unknown"
            return DiscoveredCamera.usbHostKeyPrefix + identifier
        }

        private func currentDevices() -> [ICCameraDevice] {
            lock.lock()
            defer { lock.unlock() }
            return devices
        }

        private func setAuthorizationStatus(_ status: ICAuthorizationStatus) {
            lock.lock()
            authorizationStatus = status
            lock.unlock()
        }

        // MARK: - ICDeviceBrowserDelegate

        public func deviceBrowser(
            _ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool
        ) {
            guard let camera = device as? ICCameraDevice else { return }
            let prewarm = !camera.hasOpenSession
            let added = lock.withLock {
                guard !devices.contains(where: { $0 === camera }) else { return false }
                let attachment = Attachment()
                attachments[ObjectIdentifier(camera)] = attachment
                if prewarm {
                    camera.delegate = prewarmDelegate
                    attachment.changing = .open
                }
                devices.append(camera)
                return true
            }
            guard added else { return }
            if prewarm { camera.requestOpenSession() }
            usbLogger.info(
                "USB camera attached: \(device.name ?? "unnamed", privacy: .private(mask: .hash))")
            onEvent?(.cameraAttached)
            onDeviceListChanged?()
        }

        public func deviceBrowser(
            _ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool
        ) {
            lock.lock()
            devices.removeAll { $0 === device }
            let transport = attachments.removeValue(forKey: ObjectIdentifier(device))?.transport
            lock.unlock()
            // The cable was pulled. This browser callback is the removal signal ImageCaptureCore is
            // relied on to deliver; the session's own `didRemove` was the ONLY thing wired to teardown
            // and in the field it never arrived, so the event stream stayed open, nothing reached
            // `recoverFromEndedEventChannel`, and the monitor sat on a dead session until the operator
            // force-quit (#254). Outside the lock, and identity-matched inside `closeIfDetached` so
            // unplugging a second, unrelated camera cannot kill a live session; `close()` is idempotent
            // so both callbacks arriving is harmless. [verify-on-HW: ZR, pull the USB-C cable]
            transport?.closeIfDetached(device)
            usbLogger.info(
                "USB camera detached: \(device.name ?? "unnamed", privacy: .private(mask: .hash))")
            onEvent?(.cameraDetached)
            onDeviceListChanged?()
        }

        fileprivate func adoptSession(_ transport: USBCameraTransport) throws
            -> USBDeviceCommandOwner
        {
            try lock.withLock {
                guard let attachment = attachments[ObjectIdentifier(transport.device)] else {
                    throw NativeCameraSessionError.connectionClosed
                }
                try attachment.commands.adopt(transport.sessionID)
                attachment.transport = transport
                transport.device.delegate = transport
                return attachment.commands
            }
        }

        fileprivate func parkSession(for transport: USBCameraTransport) {
            lock.withLock {
                guard let attachment = attachments[ObjectIdentifier(transport.device)],
                    attachment.transport === transport
                else { return }
                attachment.transport = nil
                transport.device.delegate = prewarmDelegate
            }
        }

        fileprivate func changingSession(_ transport: USBCameraTransport) throws -> Bool {
            try lock.withLock {
                guard let attachment = attachments[ObjectIdentifier(transport.device)],
                    attachment.transport === transport
                else {
                    throw NativeCameraSessionError.connectionClosed
                }
                return attachment.changing != nil
            }
        }

        fileprivate func request(_ change: SessionChange, for transport: USBCameraTransport) throws
        {
            try lock.withLock {
                guard let attachment = attachments[ObjectIdentifier(transport.device)],
                    attachment.transport === transport, attachment.changing == nil
                else {
                    throw NativeCameraSessionError.connectionClosed
                }
                attachment.changing = change
                attachment.requestedBy = transport.sessionID
            }
            switch change {
            case .open: transport.device.requestOpenSession()
            case .close: transport.device.requestCloseSession()
            }
        }

        /// ICC may deliver the acknowledgement to either delegate after a timeout or handoff.
        /// Only the transport that requested the change gets its result.
        @discardableResult
        fileprivate func completed(_ change: SessionChange, device: ICDevice, error: (any Error)?)
            -> Bool
        {
            lock.withLock {
                guard let attachment = attachments[ObjectIdentifier(device)] else { return false }
                guard attachment.changing == change else {
                    // A spontaneous ICC close may arrive at the parked delegate after
                    // a command timed out. A live recycle keeps its adopter instead.
                    if change == .close, error == nil, !device.hasOpenSession,
                        attachment.changing == nil
                    {
                        attachment.commands.nativeSessionEnded()
                    }
                    return false
                }
                if let transport = attachment.transport,
                    transport.sessionID == attachment.requestedBy
                {
                    transport.sessionChanged(change, error: error)
                }
                attachment.changing = nil
                attachment.requestedBy = nil
                return true
            }
        }

        /// Card-scan readiness for a USB camera row. `ready` (the session-open ack) is the moment a
        /// connect stops having to wait; measured on the ZR, the whole per-plug cost sits in front of
        /// it; `percent` is ICC's own catalog progress for the countdown.
        public func cardScanProgress(forHostKey hostKey: String) -> (ready: Bool, percent: Int)? {
            guard let device = device(forHostKey: hostKey) else { return nil }
            return (device.hasOpenSession, device.contentCatalogPercentCompleted)
        }
    }

    /// USB-C camera transport over ImageCaptureCore: `requestSendPTPCommand` maps one call onto one
    /// PTP transaction (PIMA 15740 generic containers), and `didReceivePTPEvent` delegate callbacks
    /// feed the event channel. ICC owns the USB endpoints and the underlying PTP session; unplugging
    /// the cable is surfaced by `USBCameraDeviceBrowser`'s removal callback closing this transport,
    /// which ends the event stream and fails the in-flight command with `connectionClosed`.
    // SAFETY: `@unchecked Sendable`; mutable state (`nextTransactionID`, continuations, event
    // buffer) is guarded by `lock`; transactions are serialized by `transactionGate`.
    public final class USBCameraTransport: NSObject, CameraTransport, ICCameraDeviceDelegate,
        @unchecked Sendable
    {
        public init(device: ICCameraDevice) {
            self.device = device
            let (stream, continuation) = AsyncStream<PTPEvent>.makeStream(
                bufferingPolicy: .bufferingNewest(64))
            eventStreamIterator = stream.makeAsyncIterator()
            eventContinuation = continuation
            super.init()
        }

        public let device: ICCameraDevice

        public var kind: CameraTransportKind { .usb }

        /// Stable `usb:<device-id>` host key for this transport's device.
        public var hostKey: String { USBCameraDeviceBrowser.hostKey(for: device) }

        private let transactionGate = AsyncSerialGate()
        private let lock = NSLock()
        private var nextTransactionID: UInt32 = 1
        private var isClosed = false
        fileprivate let sessionID = UUID()
        private var deviceCommands: USBDeviceCommandOwner?
        private var handshake: USBEstablishmentDeadline?
        private var openError: NativeCameraSessionError?
        private var didOpenSession = false

        var establishmentDeadline: USBEstablishmentDeadline? { lock.withLock { handshake } }
        func didEstablish() { lock.withLock { handshake = nil } }

        // Events are pushed by delegate callbacks and pulled by the session's drain loop (a single
        // consumer), buffered so a sparse reader never loses a record start/stop notification.
        private var eventStreamIterator: AsyncStream<PTPEvent>.AsyncIterator
        private let eventContinuation: AsyncStream<PTPEvent>.Continuation

        /// The native open, any prior open or recycle and the subsequent PTP handshake
        /// consume the same deadline. A parked delegate still receives late acknowledgements.
        public func open(
            timeout: Duration = CameraConnectionTimeout.usbSessionOpen, recycleFirst: Bool = false
        ) async throws {
            try await open(until: .now + timeout, recycleFirst: recycleFirst)
        }

        /// A replacement transport inherits the original establishment deadline.
        public func open(until end: ContinuousClock.Instant, recycleFirst: Bool = false)
            async throws
        {
            let deadline = USBEstablishmentDeadline(end: end)
            let browser = USBCameraDeviceBrowser.shared
            try Task.checkCancellation()
            _ = try deadline.remaining()
            let commands = try browser.adoptSession(self)
            let closed = lock.withLock {
                deviceCommands = commands
                handshake = deadline
                return isClosed
            }
            if closed {
                browser.parkSession(for: self)
                commands.release(sessionID)
                throw NativeCameraSessionError.connectionClosed
            }
            var recycled = false
            var waitedForCardScan = false
            while true {
                try Task.checkCancellation()
                let remaining = try deadline.remaining()
                let changing = try browser.changingSession(self)
                let opened = try lock.withLock {
                    if isClosed { throw NativeCameraSessionError.connectionClosed }
                    if let openError { throw openError }
                    return didOpenSession
                }
                if opened { return }
                switch USBICCSessionOpenPolicy.decision(
                    hasOpenSession: device.hasOpenSession, prewarmInFlight: changing,
                    recycleFirst: recycleFirst, recycleCompleted: recycled,
                    cardScanRunning: Self.isCardScanRunning(device),
                    waitedForCardScan: waitedForCardScan
                ) {
                case .waitForPrewarm:
                    try await Task.sleep(for: min(remaining, .milliseconds(100)))
                case .waitForCardScan:
                    waitedForCardScan = true
                    try await Task.sleep(for: min(remaining, .milliseconds(250)))
                case .recycleThenOpen:
                    try browser.request(.close, for: self)
                    recycled = true
                case .failStillOpenAfterRecycle:
                    throw NativeCameraSessionError.connectionFailed(
                        "The USB link got stuck. Unplug the cable, plug it back in, and try again.")
                case .adoptExisting:
                    try lock.withLock {
                        guard !isClosed else { throw NativeCameraSessionError.connectionClosed }
                        didOpenSession = true
                    }
                    return
                case .requestOpen:
                    try browser.request(.open, for: self)
                }
            }
        }

        fileprivate func sessionChanged(
            _ change: USBCameraDeviceBrowser.SessionChange, error: (any Error)?
        ) {
            lock.withLock {
                if let error {
                    openError = .connectionFailed(
                        "The camera refused the USB session: \(error.localizedDescription)")
                } else {
                    didOpenSession = change == .open
                }
            }
        }

        /// ICC is part way through enumerating the card of an open session. A scan that has not
        /// reported progress yet (no card, or not started) does not count, so it never holds a
        /// stale-session recycle back.
        private static func isCardScanRunning(_ device: ICCameraDevice) -> Bool {
            device.hasOpenSession && (1...99).contains(device.contentCatalogPercentCompleted)
        }

        public func executeTransaction(
            operationCode: PTPOperationCode,
            transactionID explicitTransactionID: UInt32?,
            parameters: [UInt32],
            dataPhase: PTPDataPhase,
            dataOut: Data?,
            deadline: Duration?
        ) async throws -> PTPIPTransactionResult {
            try await executeTransactionAdmitted(
                operationCode: operationCode, transactionID: explicitTransactionID,
                parameters: parameters, dataPhase: dataPhase, dataOut: dataOut,
                deadline: deadline, admission: nil)
        }

        public func executeTransaction(
            operationCode: PTPOperationCode, transactionID: UInt32?, parameters: [UInt32],
            dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?,
            admission: NikonCommandAdmission
        ) async throws -> PTPIPTransactionResult {
            try await executeTransactionAdmitted(
                operationCode: operationCode, transactionID: transactionID,
                parameters: parameters, dataPhase: dataPhase, dataOut: dataOut,
                deadline: deadline, admission: admission)
        }

        private func executeTransactionAdmitted(
            operationCode: PTPOperationCode, transactionID explicitTransactionID: UInt32?,
            parameters: [UInt32], dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?,
            admission: NikonCommandAdmission?
        ) async throws -> PTPIPTransactionResult {
            // Throws `CancellationError` if this task is cancelled while queued; the gate was never
            // acquired, so no `signal()` (the defer below is only registered after acquisition).
            let queued = ContinuousClock.now
            try await transactionGate.wait()
            defer { transactionGate.signal() }
            try Task.checkCancellation()
            try admission?.requireCurrent()

            let (commands, transactionID) = try claimTransactionID(explicit: explicitTransactionID)

            // The USB command container has no DataPhaseInfo field (PTP-IP-specific); ICC infers the
            // data direction from `outData` and the operation itself.
            _ = dataPhase
            let command = PTPUSBTransaction.commandContainer(
                operationCode: operationCode,
                transactionID: transactionID,
                parameters: parameters
            )

            let end = establishmentDeadline?.end ?? deadline.map { ContinuousClock.now + $0 }
            let sent = ContinuousClock.now
            var result: PTPIPTransactionResult = try await commands.execute(
                owner: sessionID, until: end, label: "USB \(operationCode) transaction",
                admission: admission
            ) { complete in
                device.requestSendPTPCommand(command, outData: dataOut) { first, second, error in
                    if let error { return complete(.failure(error)) }
                    complete(
                        Result {
                            try Self.decodeTransaction(
                                operationCode: operationCode, first: first, second: second)
                        })
                }
            }
            result.timing = PTPCommandTiming(queued: queued, sent: sent, received: .now)
            return result
        }

        public func nextEvent() async throws -> PTPEvent {
            guard let event = await eventStreamIterator.next() else {
                throw NativeCameraSessionError.connectionClosed
            }
            return event
        }

        /// Closes this transport when `detached` is the device backing it. The detach signal is
        /// broadcast per device, so the identity check is what keeps a second camera leaving the bus
        /// from killing an unrelated live session.
        public func closeIfDetached(_ detached: ICDevice) {
            guard detached === device else { return }
            close()
        }

        public func close() {
            lock.lock()
            let alreadyClosed = isClosed
            isClosed = true
            let commands = deviceCommands
            lock.unlock()
            guard !alreadyClosed else { return }
            eventContinuation.finish()
            // Park before releasing ownership so a superseded close cannot steal a delegate.
            USBCameraDeviceBrowser.shared.parkSession(for: self)
            commands?.release(sessionID)
        }

        /// Identifies which completion blob is the response container and decodes the pair.
        private static func decodeTransaction(
            operationCode: PTPOperationCode,
            first: Data,
            second: Data
        ) throws -> PTPIPTransactionResult {
            if let result = try? PTPUSBTransaction.result(
                operationCode: operationCode, responseBytes: second, dataBytes: first)
            {
                return result
            }
            return try PTPUSBTransaction.result(
                operationCode: operationCode, responseBytes: first, dataBytes: second)
        }

        /// A command may only be submitted after ICC has acknowledged the open or a
        /// warm session was successfully adopted, never during a pending recycle.
        private func claimTransactionID(explicit: UInt32?) throws -> (
            commands: USBDeviceCommandOwner, transactionID: UInt32
        ) {
            lock.lock()
            defer { lock.unlock() }
            guard !isClosed, didOpenSession, let deviceCommands else {
                throw NativeCameraSessionError.connectionClosed
            }
            let transactionID = explicit ?? nextTransactionID
            if explicit == nil {
                nextTransactionID = nextTransactionID == .max ? 1 : nextTransactionID + 1
            }
            return (deviceCommands, transactionID)
        }

        // MARK: - ICDeviceDelegate

        public func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
            USBCameraDeviceBrowser.shared.completed(.open, device: device, error: error)
        }

        public func deviceDidBecomeReady(_ device: ICDevice) {}

        public func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
            if !USBCameraDeviceBrowser.shared.completed(.close, device: device, error: error) {
                close()
            }
        }

        public func didRemove(_ device: ICDevice) {
            // Unplugged: end the event stream (the drain loop surfaces connectionClosed) and fail
            // any in-flight open. NOT the load-bearing detach path; field testing showed a cable pull
            // that never reached here; the browser's own `didRemove` drives teardown and this is the
            // duplicate that arrives when ICC does deliver it.
            closeIfDetached(device)
        }

        // MARK: - ICCameraDeviceDelegate

        public func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}

        public func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
            guard let event = try? PTPUSBTransaction.event(from: eventData) else {
                usbLogger.debug(
                    "Unparsable USB PTP event (\(eventData.count, privacy: .public) bytes)")
                return
            }
            eventContinuation.yield(event)
        }

        public func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}

        public func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}

        // Veto ICC's proactive per-item fetches: without these, cataloging issues a thumbnail AND a
        // metadata request to the camera for EVERY item on the card; thousands of round-trips this
        // app never reads (its media listing is its own PTP GetObjectHandles). The catalog sweep
        // itself can't be suppressed, but starving it of per-item traffic is the difference between
        // minutes and seconds on a full card. [verify-on-HW: ZR, full CFexpress]
        public func cameraDevice(_ camera: ICCameraDevice, shouldGetThumbnailOf item: ICCameraItem)
            -> Bool
        {
            false
        }

        public func cameraDevice(_ camera: ICCameraDevice, shouldGetMetadataOf item: ICCameraItem)
            -> Bool
        {
            false
        }

        public func cameraDevice(
            _ camera: ICCameraDevice,
            didReceiveThumbnail thumbnail: CGImage?,
            for item: ICCameraItem,
            error: (any Error)?
        ) {}

        public func cameraDevice(
            _ camera: ICCameraDevice,
            didReceiveMetadata metadata: [AnyHashable: Any]?,
            for item: ICCameraItem,
            error: (any Error)?
        ) {}

        public func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}

        public func cameraDevice(
            _ camera: ICCameraDevice, didCompleteDeleteFilesWithError error: (any Error)?
        ) {}

        public func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}

        public func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}

        public func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
    }

    extension USBCameraTransport: USBEstablishingTransport {}
#endif
