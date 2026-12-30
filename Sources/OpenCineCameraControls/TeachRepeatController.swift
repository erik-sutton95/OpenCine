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
        /// The gate that keeps `teachFeedback` empty. Nil when there is none, or when the host
        /// cannot tell.
        var teachRefusal: MotionRefusal? { get }
        /// Ends the app's own head tracking, which steers through the same targets.
        func stopHeadTracking()
        /// Sends the camera's Follow mode, false when the host cannot. `teachFeedback` returns once
        /// the camera has reported it.
        func requestFollowMode() -> Bool
        /// One line for each start, refusal and stop. The host adds what the camera last reported.
        func logTeach(_ event: String)
        /// The shortest time between two targets from the phone. A host whose link only sends the
        /// latest target can ask for more, so what it sends is fresher.
        var teachTargetInterval: TimeInterval { get }
    }

    extension TeachRepeatHost {
        public var teachRefusal: MotionRefusal? { nil }
        public func stopHeadTracking() {}
        public func requestFollowMode() -> Bool { false }
        public func logTeach(_ event: String) {}
        public var teachTargetInterval: TimeInterval { 0.04 }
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
        /// Why the last start or run ended, when it has a name.
        private(set) var refusal: MotionRefusal?
        /// Counts what the controller told the operator. The same sentence twice is two notices, so
        /// a repeated tap shows.
        private(set) var notice = 0
        /// Waiting for the camera to report Follow. Nothing moves yet.
        private(set) var switching = false
        public private(set) var active = false
        public private(set) var teaching = false
        /// The card's selected tab. It stays while the app runs, so the card reopens where it was.
        var showsPhoneControls = false
        /// Seconds between Play path, or the armed click, and the approach.
        var delay = 0
        public private(set) var steering = false
        private var pending: TaughtMove?
        var awaitingSave: Bool { pending != nil }
        var saveTitle: String { awaitingSave ? localized("Save") : localized("Stop & Save") }
        /// Steering with nothing to report beyond what the operator sees.
        var steady: Bool { steering && engine?.limit == nil }
        var showsCancel: Bool { teaching || engine?.phase == .armed || engine?.phase == .countdown }

        /// Where the operator dragged the steering buttons. They start at the left of the picture.
        var stackCenter: CGPoint?

        @ObservationIgnored private weak var host: (any TeachRepeatHost)?
        @ObservationIgnored private var owner: ObjectIdentifier?
        @ObservationIgnored private var token: UInt64?
        @ObservationIgnored private var engine: TeachRepeat?
        @ObservationIgnored private var aimID: UUID?
        @ObservationIgnored private var phone: PhoneLook?
        @ObservationIgnored private var pump: Task<Void, Never>?
        @ObservationIgnored private var started = 0.0
        @ObservationIgnored private var lastUpdate = 0.0
        @ObservationIgnored private var lastTick = -Double.infinity
        @ObservationIgnored private var remote = false
        @ObservationIgnored private var r3Down = false
        @ObservationIgnored private var withZoom = false
        @ObservationIgnored private var invertPan = false
        @ObservationIgnored private var savedFacing: Bool?
        @ObservationIgnored private var turn: (start: TimeInterval, last: TimeInterval)?
        @ObservationIgnored private var watch = MotionFollowWatch()
        @ObservationIgnored private var wanted: Request?
        @ObservationIgnored private var requested = 0.0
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
            clear()
            wanted = nil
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

        enum Mode: String { case steer, teach, play }
        typealias StartAim = (@escaping (GyroVector3, TimeInterval) -> Void) throws -> UUID?

        /// A start the operator asked for, kept while the camera changes to Follow.
        private struct Request {
            var mode: Mode
            var delay: Int
            var remote: Bool
            var startAim: StartAim
        }

        func start(
            _ host: any TeachRepeatHost, mode: Mode, delay: Int = 0, remote: Bool = false,
            startAim: @escaping StartAim = { try PhoneMotionDriver.shared.startAim($0) }
        ) {
            guard !active, !switching else { return }
            selectCamera(host.connectedCameraID)
            guard !host.motionSubjectTracking else { return clear() }
            wanted = Request(mode: mode, delay: delay, remote: remote, startAim: startAim)
            guard cameraID != nil, let id = host.teachSessionID, let capabilities = host.motionCapabilities else {
                say(localized("Connect a camera with gimbal feedback."))
                return
            }
            host.stopHeadTracking()
            self.host = host
            owner = id
            self.remote = remote
            withZoom = mode == .play ? saved?.changesZoom == true : mode == .teach && host.teachZoomLimit != nil
            guard let live = feedback else {
                let refusal = host.teachRefusal
                host.logTeach("\(mode.rawValue) refused: \(refusal?.token ?? "no feedback")")
                say(refusal.map(message)
                    ?? localized("Check the live view, gimbal feedback and zoom. Turn off head tracking."),
                    refusal: refusal)
                return
            }
            started = now
            watch = MotionFollowWatch()
            lastUpdate = 0
            engine = TeachRepeat(capabilities: capabilities)
            if mode != .play {
                invertPan = pictureInvertsPan
                do {
                    var aim = PhoneAim()
                    var filter = PhoneLookFilter()
                    aimID = try startAim { [weak self, invertPan] axis, timestamp in
                        guard let self, timestamp >= self.started else { return }
                        if self.engine?.phase == .idle {
                            aim = PhoneAim()
                            filter = PhoneLookFilter()
                        }
                        self.phone = aim.look(x: axis.x, y: axis.y, z: axis.z, at: timestamp, invertPan: invertPan)
                            .map { filter.smooth($0) }
                        self.phoneMoved()
                    }
                } catch {
                    host.logTeach("\(mode.rawValue) refused: no phone motion")
                    say(localized("Phone motion is unavailable."))
                    return
                }
                say(localized("Hold the phone steady"))
            } else {
                guard let saved, engine?.play(saved, at: started, live: live, delay: delay,
                    remote: remote, maxZoom: host.teachZoomLimit) == true
                else {
                    host.logTeach("play refused: camera limits")
                    say(localized("The saved path does not fit the camera's current zoom or range."))
                    return
                }
                say(remote ? localized("Armed · Click R3 to start") : localized("Getting ready"))
            }
            savedFacing = mode == .play ? saved?.startFacing : selfie
            teaching = mode == .teach
            steering = mode == .steer
            active = true
            host.logTeach("\(mode.rawValue) started")
            startPump()
        }

        /// Paces a path and a wait, and notices a phone that stopped reporting. A phone that steers
        /// sets its own pace in `phoneMoved`.
        private func startPump() {
            pump = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, self.active || self.switching else { return }
                    if self.now - self.lastTick >= Self.pumpInterval { self.tick() }
                    do { try await Task.sleep(for: .seconds(Self.pumpInterval)) } catch { return }
                }
            }
        }

        private static let pumpInterval: TimeInterval = 0.04

        /// Steers with the sample that just arrived. Waiting for the pump would add its period.
        private func phoneMoved() {
            guard steering || teaching, pump != nil, let host else { return }
            // Samples come at their own period. Take the one nearest the interval.
            if now - lastTick >= host.teachTargetInterval - PhoneMotionDriver.aimInterval / 2 { tick() }
        }

        /// Asks the camera for Follow and repeats the refused start once the camera reports it.
        func switchToFollow(_ host: any TeachRepeatHost, startAim: StartAim? = nil) {
            guard !active, !switching, refusal?.offersFollow == true, wanted != nil,
                host.connectedCameraID == cameraID
            else { return }
            if let startAim { wanted?.startAim = startAim }
            guard host.requestFollowMode() else {
                let refusal = host.teachRefusal ?? .followNotConfirmed
                host.logTeach("follow refused: \(refusal.token)")
                self.host = host
                say(message(refusal), refusal: refusal)
                return
            }
            self.host = host
            owner = host.teachSessionID
            requested = now
            switching = true
            host.logTeach("follow requested")
            say(localized("Switching mode…"))
            startPump()
        }

        /// The mode change itself can move the head, so the run starts from a settled pose.
        private static let followSettle: TimeInterval = 0.5
        private static let followWait: TimeInterval = 3

        private func waitForFollow() {
            guard let host, let wanted, host.connectedCameraID == cameraID, host.teachSessionID == owner else {
                return endWait(.liveView)
            }
            let waited = now - requested
            if waited >= Self.followSettle, host.teachFeedback != nil {
                switching = false
                release()
                host.logTeach("follow confirmed")
                return start(host, mode: wanted.mode, delay: wanted.delay, remote: wanted.remote,
                    startAim: wanted.startAim)
            }
            let refusal = host.teachRefusal
            switch refusal {
            case .liveView, .otherMove, .subjectTracking: endWait(refusal)
            case nil, .mode, .modeUnconfirmed, .unknownMode:
                if waited >= Self.followWait { endWait(.followNotConfirmed) }
            default:
                if waited >= Self.followWait { endWait(refusal) }
            }
        }

        private func endWait(_ refusal: MotionRefusal?) {
            let reason = refusal ?? .followNotConfirmed
            host?.logTeach("follow not confirmed: \(reason.token)")
            switching = false
            release()
            say(message(reason), refusal: reason)
        }

        var followTitle: String { localized("Switch to \(followLabel)") }
        private var followLabel: String { GimbalMode.follow.label(in: labels) }
        private var labels: CameraLabelProfile { (host as? any GimbalPanelHost)?.cameraLabelProfile ?? .standard }
        private func message(_ refusal: MotionRefusal) -> String { refusal.message(in: labels) }

        private func clear() {
            status = ""
            refusal = nil
        }

        private func say(_ text: String, refusal: MotionRefusal? = nil) {
            status = text
            self.refusal = refusal
            notice += 1
        }

        func recordSteering() {
            guard steering, engine?.phase == .steering, let host, let phone else { return }
            withZoom = host.teachZoomLimit != nil
            guard let live = feedback, pictureInvertsPan == invertPan,
                engine?.teach(at: now, live: live, phone: phone) == true
            else { return feedbackLost() }
            steering = false
            teaching = true
            lastUpdate = 0
            status = localized("Saving path")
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
                return interrupted(localized("No path saved. Steer a little longer with the live view running."))
            }
            take.selfie = savedFacing
            pending = take
            release()
            status = take.duration == 120 ? localized("120 s reached. Save or cancel this path.")
                : localized("Path ready. Save or cancel it.")
        }

        func save() {
            guard teaching, let cameraID else { return }
            finishCapture()
            guard let move = pending else { return }
            host?.logTeach("path captured")
            end()
            guard let data = try? JSONEncoder().encode(move) else {
                say(localized("No path saved. Steer a little longer with the live view running."))
                return
            }
            storage.set(data, forKey: key(cameraID))
            saved = move
            say(localized("Path saved"))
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

        /// The host ends the run for a reason of its own, such as a mode change on the camera or the
        /// stick. The operator sees the reason when the host can name it. A wait for Follow goes on:
        /// the camera still reports the old mode at first.
        public func interrupt() {
            guard active else { return }
            stop(host?.teachRefusal, otherwise: localized("Stopped"))
        }

        public func cancel() {
            guard active || switching else { return }
            host?.logTeach("stopped")
            end()
            say(localized("Stopped"))
        }

        /// Ends whatever runs and forgets what the card said, so it opens fresh.
        func closeCard() {
            cancel()
            clear()
        }

        private func end() {
            release()
            switching = false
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

        private func interrupted(_ reason: String) { stop(nil, otherwise: reason) }

        /// The gate that took the feedback away, or the plain fact when the host cannot name it.
        private func feedbackLost(otherwise reason: String = localized("Camera feedback lost")) {
            stop(host?.teachRefusal, otherwise: reason)
        }

        private func stop(_ refusal: MotionRefusal?, otherwise reason: String) {
            let text = refusal.map(message) ?? reason
            let mode: Mode = steering ? .steer : teaching ? .teach : .play
            host?.logTeach("\(mode.rawValue) stopped: \(refusal?.token ?? reason)")
            end()
            say(text, refusal: refusal)
        }

        func tick() {
            let time = now
            lastTick = time
            if switching { return waitForFollow() }
            guard active else { return }
            guard let host, let live = feedback else { return feedbackLost() }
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
            guard let engine, engine.phase != .stopped else {
                return interrupted(localized("Motion limit or timing gap"))
            }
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
                else { return feedbackLost(otherwise: localized("Gimbal control unavailable")) }
            }
            // At a stop the target can rest beyond what the head reaches. That is a limit, not a stall.
            if watch.stalled(target: engine.limit == nil ? target : nil, live: live, at: time) {
                return stop(.notFollowing, otherwise: "")
            }
            if teaching, engine.elapsed == 120 {
                finishCapture()
                return
            }
            if engine.phase == .finished {
                host.logTeach("play finished")
                end()
                say(localized("Path finished"))
                return
            }
            let warning: String?
            switch engine.limit {
            case .tilt: warning = localized("Tilt limit")
            case .pan: warning = localized("Pan limit")
            default: warning = nil
            }
            if steering {
                let message = warning ?? localized("Steering. Turn or tilt the phone.")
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
                status = withZoom ? localized("Saving path and zoom · \(elapsed) / 120 s")
                    : localized("Saving path · \(elapsed) / 120 s")
            case .armed: status = localized("Armed · Click R3 to start")
            case .countdown: status = localized("Starting in \(engine.remaining) s")
            case .approach: status = localized("Moving to the start")
            case .playing: status = localized("Playing · \(elapsed) s")
            default: break
            }
        }
    }

    #if DEBUG
        extension TeachRepeatController {
            /// The states of the Phone tab for a presentation review.
            public enum Review: String, Sendable { case idle, steering, saving, saved, refusal, switching }

            /// Shows `state` without a camera, a sensor or a run. SIMULATED: only Stop and the tabs act.
            public func review(_ state: Review) {
                cancel()
                clear()
                showsPhoneControls = true
                let path = #"{"samples":[{"time":0,"yaw":0,"pitch":0,"zoom":1},{"time":12.4,"yaw":40,"pitch":5,"zoom":1}]}"#
                saved = state == .saved ? try? JSONDecoder().decode(TaughtMove.self, from: Data(path.utf8)) : nil
                switch state {
                case .idle, .saved: break
                case .steering:
                    active = true
                    steering = true
                    say(localized("Steering. Turn or tilt the phone."))
                case .saving:
                    active = true
                    teaching = true
                    say(localized("Saving path · \("4.2") / 120 s"))
                case .refusal: say(message(.mode(.fpv)), refusal: .mode(.fpv))
                case .switching:
                    switching = true
                    say(localized("Switching mode…"))
                }
            }
        }
    #endif
#endif
