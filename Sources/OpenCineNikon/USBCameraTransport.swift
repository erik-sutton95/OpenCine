#if os(iOS)

    import Foundation
    import ImageCaptureCore
    import os

    private let usbLogger = Logger(
        subsystem: "OpenCineNikon",
        category: "camera-usb"
    )

    // SAFETY: this immutable adapter talks to the same ICC object for one attachment.
    private struct ImageCaptureDevice: USBSessionDevice, @unchecked Sendable {
        let camera: ICCameraDevice

        var status: (open: Bool, catalogPercent: Int) {
            guard camera.hasOpenSession else { return (false, 0) }
            return (true, camera.contentCatalogPercentCompleted)
        }

        func request(
            _ change: USBSessionChange, completion: @escaping @Sendable ((any Error)?) -> Void
        ) {
            switch change {
            case .open: camera.requestOpenSession(options: nil, completion: completion)
            case .close: camera.requestCloseSession(options: nil, completion: completion)
            }
        }
    }

    /// The delegate stays installed from attachment through removal. Requested changes
    /// use ICC's per-request completions. A delegate close can also mean loss of control.
    extension USBDeviceSessionCoordinator: ICCameraDeviceDelegate {
        func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {}
        func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
            nativeSessionEnded(confirmed: error == nil)
        }
        func didRemove(_ device: ICDevice) { detach() }
        func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
        func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
            guard let event = try? PTPUSBTransaction.event(from: eventData) else {
                usbLogger.debug(
                    "Unparsable USB PTP event (\(eventData.count, privacy: .public) bytes)")
                return
            }
            deliver(event)
        }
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

    /// Discovers local ICC devices. Host keys can be reused after a cable pull, so
    /// ownership follows the attached object and never a saved camera name or key.
    // SAFETY: lock guards the list, coordinators, authorization and callbacks.
    public final class USBCameraDeviceBrowser: NSObject, ICDeviceBrowserDelegate,
        @unchecked Sendable
    {
        public static let shared = USBCameraDeviceBrowser()

        private let browser = ICDeviceBrowser()
        private let lock = NSLock()
        private var devices: [ICCameraDevice] = []
        private var sessions: [ObjectIdentifier: USBDeviceSessionCoordinator] = [:]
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
            let session = USBDeviceSessionCoordinator(device: ImageCaptureDevice(camera: camera))
            let added = lock.withLock {
                let key = ObjectIdentifier(camera)
                guard sessions[key] == nil else { return false }
                sessions[key] = session
                camera.delegate = session
                devices.append(camera)
                return true
            }
            guard added else { return }
            session.prewarm()
            usbLogger.info(
                "USB camera attached: \(device.name ?? "unnamed", privacy: .private(mask: .hash))")
            onEvent?(.cameraAttached)
            onDeviceListChanged?()
        }

        public func deviceBrowser(
            _ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool
        ) {
            let session = lock.withLock {
                devices.removeAll { $0 === device }
                let session = sessions.removeValue(forKey: ObjectIdentifier(device))
                if let session, device.delegate === session { device.delegate = nil }
                return session
            }
            // ICC does not always deliver the device delegate's removal (#254).
            // The browser signal independently ends this attachment's commands and events.
            session?.detach()
            usbLogger.info(
                "USB camera detached: \(device.name ?? "unnamed", privacy: .private(mask: .hash))")
            onEvent?(.cameraDetached)
            onDeviceListChanged?()
        }

        fileprivate func session(for device: ICCameraDevice) throws -> USBDeviceSessionCoordinator {
            try lock.withLock {
                guard let session = sessions[ObjectIdentifier(device)] else {
                    throw NativeCameraSessionError.connectionClosed
                }
                return session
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

    /// One adopter of the device's ICC session. Commands and events are scoped to
    /// this transport even when the underlying session stays warm between connections.
    // SAFETY: lock guards the binding. The session has one event reader.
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

        private let lock = NSLock()
        private let sessionID = UUID()
        private var coordinator: USBDeviceSessionCoordinator?
        private var isClosed = false

        var establishmentDeadline: USBEstablishmentDeadline? {
            lock.withLock { coordinator }?.deadline(for: sessionID)
        }

        func didEstablish() throws {
            try boundSession().didEstablish(sessionID)
        }

        private func boundSession() throws -> USBDeviceSessionCoordinator {
            try lock.withLock {
                guard let coordinator else { throw NativeCameraSessionError.connectionClosed }
                return coordinator
            }
        }

        // Events are pushed by delegate callbacks and pulled by the session's drain loop (a single
        // consumer), buffered so a sparse reader never loses a record start/stop notification.
        private var eventStreamIterator: AsyncStream<PTPEvent>.AsyncIterator
        private let eventContinuation: AsyncStream<PTPEvent>.Continuation

        /// The native open, any prior open or recycle and the subsequent PTP handshake
        /// consume the same deadline, including late acknowledgements after a handoff.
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
            try Task.checkCancellation()
            _ = try deadline.remaining()
            let session = try USBCameraDeviceBrowser.shared.session(for: device)
            try lock.withLock {
                guard !isClosed, coordinator == nil else {
                    throw NativeCameraSessionError.connectionClosed
                }
                try session.adopt(sessionID, deadline: deadline, events: eventContinuation)
                coordinator = session
            }
            do {
                try await session.open(sessionID, recycleFirst: recycleFirst)
            } catch {
                close()
                throw error
            }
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
                parameters: parameters, dataOut: dataOut,
                deadline: deadline, admission: nil)
        }

        public func executeTransaction(
            operationCode: PTPOperationCode, transactionID: UInt32?, parameters: [UInt32],
            dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?,
            admission: NikonCommandAdmission
        ) async throws -> PTPIPTransactionResult {
            try await executeTransactionAdmitted(
                operationCode: operationCode, transactionID: transactionID,
                parameters: parameters, dataOut: dataOut,
                deadline: deadline, admission: admission)
        }

        private func executeTransactionAdmitted(
            operationCode: PTPOperationCode, transactionID explicitTransactionID: UInt32?,
            parameters: [UInt32], dataOut: Data?, deadline: Duration?,
            admission: NikonCommandAdmission?
        ) async throws -> PTPIPTransactionResult {
            // ICC infers direction from the operation and outData. USB has no
            // PTP-IP DataPhaseInfo field.
            try await boundSession().execute(
                owner: sessionID, operation: operationCode, transactionID: explicitTransactionID,
                parameters: parameters, timeout: deadline, admission: admission
            ) { command, complete in
                device.requestSendPTPCommand(command, outData: dataOut) { first, second, error in
                    if let error { return complete(.failure(error)) }
                    complete(
                        Result {
                            try Self.decodeTransaction(
                                operationCode: operationCode, first: first, second: second)
                        })
                }
            }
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

        deinit { close() }

        public func close() {
            let session = lock.withLock {
                isClosed = true
                defer { coordinator = nil }
                return coordinator
            }
            session?.release(sessionID)
            eventContinuation.finish()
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

        // Keep the public delegate conformance for existing clients. The browser
        // installs only the attachment's coordinator, never an individual transport.
        public func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {}

        public func deviceDidBecomeReady(_ device: ICDevice) {}

        public func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
            closeIfDetached(device)
        }

        public func didRemove(_ device: ICDevice) {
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
