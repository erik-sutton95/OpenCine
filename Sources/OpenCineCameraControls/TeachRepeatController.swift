#if os(iOS)
    import Foundation
    import Observation
    import OpenCineCameraVocabulary
    import OpenCineGyro
    import OpenCineGyroApple
    import OpenCineMotion

    /// A target stream belongs to one connection. The app supplies measured feedback
    /// and retires the stream before another input takes control.
    @MainActor public protocol TeachRepeatHost: AnyObject {
        var teachController: TeachRepeatController? { get }
        var connectedCameraID: UUID? { get }
        var teachSessionID: ObjectIdentifier? { get }
        var motionCapabilities: MotionCapabilities? { get }
        var teachFeedback: GimbalWaypoint? { get }
        var teachZoomLimit: Double? { get }
        var teachZoomReceivedAt: Double? { get }
        var gamepadConnected: Bool { get }
        var motionSubjectTracking: Bool { get }
        func stopMotionSubjectTracking()
        /// True when ready, nil while the camera turns, false if the turn is unsafe.
        func preparePhoneFacing(selfie: Bool, send: Bool) -> Bool?
        func beginTeachTargets(zoom: Bool) -> UInt64?
        func sendTeachTarget(_ target: GimbalWaypoint, zoom: Double?, token: UInt64) -> Bool
        func endTeachTargets(token: UInt64)
    }

    extension TeachRepeatHost {
        public var teachZoomReceivedAt: Double? { nil }
        public var motionSubjectTracking: Bool { false }
        public func stopMotionSubjectTracking() {}
        public func preparePhoneFacing(selfie: Bool, send: Bool) -> Bool? { true }
    }

    /// One target stream handles free steering and optional motion capture.
    /// Playback never reads a phone sensor or touches camera REC.
    @MainActor @Observable public final class TeachRepeatController {
        private let storage: UserDefaults
        private let keyPrefix: String
        private let uptime: () -> TimeInterval
        @ObservationIgnored private var cameraID: UUID?
        private func key(_ id: UUID) -> String { keyPrefix + id.uuidString }
        private(set) var saved: TaughtMove?
        private(set) var status = ""
        public private(set) var active = false
        public private(set) var teaching = false
        var showsPhoneControls = false
        public private(set) var steering = false
        private var pending: TaughtMove?
        var awaitingSave: Bool { pending != nil }
        var saveTitle: String { awaitingSave ? localized("Save") : localized("Stop & Save") }
        var showsCancel: Bool { teaching || engine?.phase == .armed || engine?.phase == .countdown }

        @ObservationIgnored private weak var host: (any TeachRepeatHost)?
        @ObservationIgnored private var owner: ObjectIdentifier?
        @ObservationIgnored private var token: UInt64?
        @ObservationIgnored private var engine: TeachRepeat?
        @ObservationIgnored private var aimID: UUID?
        @ObservationIgnored private var phone: PhoneLook?
        @ObservationIgnored private var pump: Task<Void, Never>?
        @ObservationIgnored private var started = 0.0
        @ObservationIgnored private var lastUpdate = 0.0
        @ObservationIgnored private var remote = false
        @ObservationIgnored private var r3Down = false
        @ObservationIgnored private var withZoom = false
        @ObservationIgnored private var invertPan = false
        @ObservationIgnored private var savedFacing: Bool?
        @ObservationIgnored private var turn: (start: TimeInterval, last: TimeInterval)?
        private var selfie: Bool? { (host as? any GimbalPanelHost)?.gimbalPoseInvertPan }

        public convenience init(storage: UserDefaults, keyPrefix: String) {
            self.init(storage: storage, keyPrefix: keyPrefix, uptime: { ProcessInfo.processInfo.systemUptime })
        }

        init(storage: UserDefaults, keyPrefix: String, uptime: @escaping () -> TimeInterval) {
            self.storage = storage
            self.keyPrefix = keyPrefix
            self.uptime = uptime
        }

        func selectCamera(_ id: UUID?) {
            guard cameraID != id else { return }
            cancel()
            status = ""
            cameraID = id
            saved = id.flatMap { storage.data(forKey: key($0)) }
                .flatMap { try? JSONDecoder().decode(TaughtMove.self, from: $0) }
        }

        private var now: Double { uptime() }

        private var feedback: GimbalWaypoint? {
            guard let host, host.teachSessionID == owner, host.connectedCameraID == cameraID,
                host.teachController === self, !host.motionSubjectTracking,
                var live = host.teachFeedback
            else { return nil }
            if withZoom {
                guard let limit = host.teachZoomLimit, live.zoom >= 1, live.zoom <= limit else { return nil }
            } else {
                live.zoom = 1
            }
            return live
        }

        private var pictureInvertsPan: Bool {
            guard let panel = host as? any GimbalPanelHost else { return false }
            return GimbalStick.liveInvertPan(poseInvert: panel.gimbalPoseInvertPan,
                assistMirror: panel.assistMirrorsHorizontally)
        }

        // Rear lens direction works in either screen orientation. At vertical only
        // heading is undefined. Keep the last pan while fresh tilt samples arrive,
        // then resume relative to the new heading without a half-turn jump.
        struct PhoneAim {
            private var lastPan: Double?
            private var lastSample: Double?
            private var offset = 0.0
            private var holding = false

            mutating func look(x: Double, y: Double, z: Double, at time: Double, invertPan: Bool) -> PhoneLook? {
                let horizontal = hypot(x, y)
                guard horizontal.isFinite, z.isFinite, time.isFinite else { return nil }
                if let lastSample, !HeadTrackNative.headSampleIsFresh(measuredAt: lastSample, now: time) { return nil }
                lastSample = time
                let pitch = atan2(z, horizontal) * 180 / .pi
                if horizontal < (holding ? 0.15 : 0.1) {
                    guard let lastPan, abs(z) > 0.9 else { return nil }
                    holding = true
                    return PhoneLook(yaw: lastPan, pitch: pitch, at: time)
                }
                let yaw = atan2(invertPan ? -x : x, y) * 180 / .pi
                if holding, let lastPan {
                    offset = lastPan - yaw
                    holding = false
                }
                let pan = GimbalPath.wrapAngle(yaw + offset)
                lastPan = pan
                return PhoneLook(yaw: pan, pitch: pitch, at: time)
            }
        }

        enum Mode { case steer, teach, play }

        func start(
            _ host: any TeachRepeatHost, mode: Mode, delay: Int = 0, remote: Bool = false,
            startAim: (@escaping (GyroVector3, TimeInterval) -> Void) throws -> UUID? = {
                try PhoneMotionDriver.shared.startAim($0)
            }
        ) {
            guard !active else { return }
            selectCamera(host.connectedCameraID)
            guard !host.motionSubjectTracking else { status = ""; return }
            guard cameraID != nil, let id = host.teachSessionID, let capabilities = host.motionCapabilities else {
                status = localized("Connect a camera with gimbal feedback.")
                return
            }
            self.host = host
            owner = id
            self.remote = remote
            withZoom = mode == .play ? saved?.changesZoom == true : mode == .teach && host.teachZoomLimit != nil
            guard let live = feedback else {
                status = localized("Check the live view, gimbal feedback and zoom. Turn off head tracking.")
                return
            }
            started = now
            lastUpdate = 0
            engine = TeachRepeat(capabilities: capabilities)
            if mode != .play {
                invertPan = pictureInvertsPan
                do {
                    var aim = PhoneAim()
                    aimID = try startAim { [weak self, invertPan] axis, timestamp in
                        guard let self, timestamp >= self.started else { return }
                        if self.engine?.phase == .idle { aim = PhoneAim() }
                        self.phone = aim.look(x: axis.x, y: axis.y, z: axis.z, at: timestamp, invertPan: invertPan)
                    }
                } catch {
                    status = localized("Phone motion is unavailable.")
                    return
                }
                status = localized("Hold the phone steady")
            } else {
                guard let saved, engine?.play(saved, at: started, live: live, delay: delay,
                    remote: remote, maxZoom: host.teachZoomLimit) == true
                else {
                    status = localized("Check the saved move against current camera limits.")
                    return
                }
                status = remote ? localized("Armed · Click R3 to start") : localized("Preparing move")
            }
            savedFacing = mode == .play ? saved?.startFacing : selfie
            teaching = mode == .teach
            steering = mode == .steer
            active = true
            pump = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, self.active else { return }
                    self.tick()
                    do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                }
            }
        }

        func recordSteering() {
            guard steering, engine?.phase == .steering, let host, let phone else { return }
            withZoom = host.teachZoomLimit != nil
            guard let live = feedback, pictureInvertsPan == invertPan,
                engine?.teach(at: now, live: live, phone: phone) == true
            else { return interrupted() }
            steering = false
            teaching = true
            lastUpdate = 0
            status = localized("Recording move")
        }

        func center() {
            guard steering || teaching, let phone, let live = feedback else { return }
            guard phone.fresh(now, since: started), pictureInvertsPan == invertPan else { return }
            engine?.recenter(live: live, phone: phone, selfie: selfie == true)
        }

        func prepareForRecordConfirmation() {
            if teaching { finishCapture() } else { cancel() }
        }

        // Release the motor and sensor before the dialog covers Stop. Only Save
        // replaces the previous move, even if the operator dismisses video REC.
        private func finishCapture() {
            guard pending == nil else { return }
            let live = feedback
            let time = now
            guard var take = engine?.save(at: time, live: live) else {
                return interrupted(localized("No move saved. Try a longer move with live feedback."))
            }
            take.selfie = savedFacing
            pending = take
            release()
            status = take.duration == 120 ? localized("120 s reached. Save or cancel this move.")
                : localized("Move captured. Save or cancel this move.")
        }

        func save() {
            guard teaching, let cameraID else { return }
            finishCapture()
            guard let move = pending else { return }
            cancel()
            guard let data = try? JSONEncoder().encode(move) else {
                status = localized("No move saved. Try a longer move with live feedback.")
                return
            }
            storage.set(data, forKey: key(cameraID))
            saved = move
            status = localized("Move saved")
        }

        public func manualZoom() {
            if !teaching && !steering { cancel() }
        }

        func rightStickButton(down: Bool, canDrive: Bool) {
            let pressed = down && !r3Down
            r3Down = down
            guard pressed, active, remote else { return }
            // Zoom or another input can block starting. A second click must always stop.
            if engine?.phase == .armed && !canDrive { return }
            guard engine?.phase == .armed, feedback != nil else {
                cancel()
                return
            }
            let time = now
            engine?.trigger(at: time)
            lastUpdate = 0
            tick()
        }

        func remoteDisconnected() {
            if remote { cancel() }
        }

        public func cancel() {
            guard active else { return }
            release()
            engine?.cancel()
            host = nil
            owner = nil
            turn = nil
            savedFacing = nil
            remote = false
            teaching = false
            steering = false
            pending = nil
            active = false
            status = localized("Stopped")
        }

        private func release() {
            pump?.cancel()
            pump = nil
            if let aimID { PhoneMotionDriver.shared.stopAim(aimID) }
            aimID = nil
            phone = nil
            if let token, host?.teachSessionID == owner { host?.endTeachTargets(token: token) }
            token = nil
        }

        private func interrupted(_ reason: String = localized("Camera feedback lost")) {
            cancel()
            status = reason
        }

        func tick() {
            let time = now
            guard let host, let live = feedback else { return interrupted() }
            if steering || teaching {
                guard pictureInvertsPan == invertPan else { return interrupted(localized("Picture direction changed")) }
                guard let phone, phone.fresh(time, since: started) else {
                    if engine?.phase != .idle || time - started > 2 {
                        interrupted(localized("Phone motion lost. Hold the screen facing you."))
                    }
                    return
                }
                if engine?.phase == .idle {
                    let ready = steering ? engine?.steer(at: time, live: live, phone: phone)
                        : engine?.teach(at: time, live: live, phone: phone)
                    guard ready == true else { return interrupted(localized("Gimbal outside control range")) }
                }
            }
            // The camera turn replaces no live stream. Rebase the approach only after
            // measured arrival, without running a second countdown or remote trigger.
            if let turn {
                guard let selfie = savedFacing, let saved, time - turn.start <= 5,
                    (0...0.3).contains(time - turn.last)
                else { return interrupted(localized("Camera turn timed out")) }
                self.turn?.last = time
                guard let ready = host.preparePhoneFacing(selfie: selfie, send: false) else { return }
                guard ready, engine?.play(saved, at: time, live: live, delay: 0,
                    remote: false, maxZoom: host.teachZoomLimit) == true
                else { return interrupted(localized("Check camera direction")) }
            }
            let target = engine?.tick(at: time, live: live, phone: phone, maxZoom: withZoom ? host.teachZoomLimit : nil,
                zoomReceivedAt: teaching && withZoom ? host.teachZoomReceivedAt : nil)
            guard let engine, engine.phase != .stopped else { return interrupted(localized("Motion limit or timing gap")) }
            if let target {
                if token == nil {
                    // A first target can only occur after Play, R3 and any selected delay.
                    if !steering && !teaching, turn == nil, let selfie = savedFacing {
                        guard let ready = host.preparePhoneFacing(selfie: selfie, send: true) else {
                            turn = (time, time)
                            status = localized("Returning to saved direction")
                            return
                        }
                        guard ready else { return interrupted(localized("Check camera direction")) }
                    }
                    turn = nil
                    token = host.beginTeachTargets(zoom: !teaching && withZoom)
                }
                guard let token, host.sendTeachTarget(target, zoom: engine.zoom, token: token)
                else { return interrupted(localized("Gimbal control unavailable")) }
            }
            if teaching, engine.elapsed == 120 {
                finishCapture()
                return
            }
            if engine.phase == .finished {
                cancel()
                status = localized("Move complete")
                return
            }
            let warning: String?
            switch engine.limit {
            case .tilt: warning = localized("Tilt limit")
            case .pan: warning = localized("Pan limit")
            default: warning = nil
            }
            if steering {
                let message = warning ?? LiveGimbalCopy.phoneControl
                if status != message { status = message }
                return
            }
            guard time - lastUpdate >= 0.2 else { return }
            lastUpdate = time
            let elapsed = String(format: "%.1f", engine.elapsed)
            switch engine.phase {
            case .teaching:
                if let warning {
                    status = "\(warning) · \(elapsed) / 120 s"
                    return
                }
                status = withZoom ? localized("Move + zoom · \(elapsed) / 120 s")
                    : localized("Move · \(elapsed) / 120 s")
            case .armed: status = localized("Armed · Click R3 to start")
            case .countdown: status = localized("Starting in \(engine.remaining) s")
            case .approach: status = localized("Moving to the start")
            case .playing: status = localized("Playing · \(elapsed) s")
            default: break
            }
        }
    }
#endif
