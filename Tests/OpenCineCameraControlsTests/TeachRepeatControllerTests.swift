#if os(iOS)
    import Foundation
    import OpenCineCameraVocabulary
    import OpenCineGyro
    import OpenCineMotion
    import Testing

    @testable import OpenCineCameraControls

    @MainActor @Suite struct TeachRepeatControllerTests {
        @MainActor private final class Host: TeachRepeatHost {
            let camera = UUID()
            var connectedCameraID: UUID? { camera }
            var teachSessionID: ObjectIdentifier? { ObjectIdentifier(self) }
            let gamepadConnected = true
            let teachZoomLimit: Double? = nil
            let motionCapabilities: MotionCapabilities? = .init(
                axes: [.pan, .tilt], frame: .handle,
                bounds: .init(pan: -90...90, tilt: -45...45),
                maxRateDegPerSec: 30, feedbackMaxAge: .milliseconds(300),
                arrivalToleranceDeg: 0.5, pose: .supported)
            var teachController: TeachRepeatController?
            var teachFeedback: GimbalWaypoint? = .init(yawDeg: 0, pitchDeg: 0, zoom: 1)
            var targets: [GimbalWaypoint] = []
            var driving = false
            var motionSubjectTracking = false
            var turnReady = true
            var turns = [Bool]()

            var teachRefusal: MotionRefusal?
            var headTracking = false
            /// What the camera does with a Follow request: nothing, or report it on the next tick.
            var takesFollow = true
            var followRequests = 0
            var log = [String]()

            func stopHeadTracking() { headTracking = false }
            func requestFollowMode() -> Bool {
                followRequests += 1
                teachRefusal = .modeUnconfirmed
                return takesFollow
            }
            func logTeach(_ event: String) { log.append(event) }
            func refuse(_ refusal: MotionRefusal) {
                teachRefusal = refusal
                teachFeedback = nil
            }
            func ready() {
                teachRefusal = nil
                teachFeedback = .init(yawDeg: 0, pitchDeg: 0, zoom: 1)
            }

            func preparePhoneFacing(selfie: Bool, send: Bool) -> Bool? {
                if turnReady { return true }
                if send { turns.append(selfie) }
                return nil
            }

            func beginTeachTargets(zoom: Bool) -> UInt64? {
                driving = true
                return 1
            }
            func sendTeachTarget(_ target: GimbalWaypoint, zoom: Double?, token: UInt64) -> Bool {
                targets.append(target)
                return true
            }
            func endTeachTargets(token: UInt64) { driving = false }
        }

        /// A steering run with a phone the test turns and a clock the test moves.
        @MainActor private final class Steering {
            let host = Host()
            let control: TeachRepeatController
            private var aim: ((GyroVector3, TimeInterval) -> Void)?
            private let clock: Clock

            @MainActor final class Clock { var time = 0.0 }

            init() {
                let clock = Clock()
                self.clock = clock
                control = TeachRepeatController(
                    storage: UserDefaults(suiteName: "SIMULATED.steer") ?? .standard, keyPrefix: "steer.",
                    uptime: { clock.time })
                host.teachController = control
            }

            func start() { control.start(host, mode: .steer, startAim: startAim) }
            func switchToFollow() { control.switchToFollow(host, startAim: startAim) }
            private func startAim(_ receive: @escaping (GyroVector3, TimeInterval) -> Void) -> UUID? {
                aim = receive
                receive(.init(x: 0, y: 1, z: 0), clock.time)
                return nil
            }

            /// Moves the clock an eighth of a second at a time, with the phone turned `yaw` degrees.
            func run(_ seconds: Double, yaw: Double = 0) {
                for _ in 0..<Int(seconds * 8) {
                    sample(after: 0.125, yaw: yaw)
                    control.tick()
                }
            }

            /// One reading of the phone's sensor, without the pump.
            func sample(after seconds: Double, yaw: Double) {
                clock.time += seconds
                let angle = yaw * .pi / 180
                aim?(.init(x: sin(angle), y: cos(angle), z: 0), clock.time)
            }
        }

        @Test func aRefusedStartNamesTheReasonAndARepeatedTapIsANewNotice() {
            let steering = Steering()
            steering.host.refuse(.mode(.fpv))
            steering.start()
            #expect(!steering.control.active && steering.control.refusal == .mode(.fpv))
            #expect(steering.control.status == "The camera is in FPV. Phone Control needs Follow.")
            let first = steering.control.notice
            steering.start()
            #expect(steering.control.notice == first + 1 && steering.control.refusal == .mode(.fpv))
            #expect(steering.host.log == ["steer refused: mode=FPV", "steer refused: mode=FPV"])
            // A host that cannot name the gate keeps the general sentence.
            steering.host.teachRefusal = nil
            steering.start()
            #expect(steering.control.refusal == nil)
            #expect(steering.control.status == "Check the live view, gimbal feedback and zoom. Turn off head tracking.")
        }

        @Test func switchToFollowSteersOnlyAfterTheCameraReportsIt() {
            let steering = Steering()
            steering.host.refuse(.mode(.fpv))
            steering.start()
            steering.switchToFollow()
            #expect(steering.host.followRequests == 1 && steering.control.switching && !steering.control.active)
            // Reports of the old mode end other runs on the way. They must not end the wait.
            steering.control.interrupt()
            steering.run(1)
            #expect(steering.control.switching && !steering.host.driving)
            steering.host.ready()
            steering.run(0.25)
            #expect(steering.control.active && steering.control.steering && !steering.control.switching)
            #expect(steering.host.driving && steering.control.refusal == nil)
            #expect(steering.host.log == ["steer refused: mode=FPV", "follow requested", "follow confirmed", "steer started"])
        }

        @Test func aCameraThatDoesNotReportFollowIsNamedAfterTheWait() {
            let steering = Steering()
            steering.host.refuse(.mode(.directionLock))
            steering.start()
            steering.switchToFollow()
            steering.run(2.875)
            #expect(steering.control.switching)
            steering.run(0.25)
            #expect(!steering.control.switching && !steering.host.driving)
            #expect(steering.control.refusal == .followNotConfirmed)
            // The offer stays, and the operator can also stop the wait.
            steering.switchToFollow()
            #expect(steering.control.switching && steering.host.followRequests == 2)
            steering.control.cancel()
            steering.host.ready()
            steering.run(1)
            #expect(!steering.control.switching && !steering.control.active && !steering.host.driving)
        }

        @Test func anotherMoveEndsTheWaitForFollow() {
            let steering = Steering()
            steering.host.refuse(.mode(.fpv))
            steering.start()
            steering.switchToFollow()
            steering.host.teachRefusal = .otherMove
            steering.run(0.125)
            #expect(!steering.control.switching && steering.control.refusal == .otherMove)
            steering.host.ready()
            steering.run(1)
            #expect(!steering.control.active && !steering.host.driving)
        }

        @Test func startingTurnsHeadTrackingOff() {
            let steering = Steering()
            steering.host.headTracking = true
            steering.start()
            #expect(!steering.host.headTracking && steering.control.active)
        }

        @Test func aGimbalThatDoesNotFollowStopsTheRunAndSaysSo() {
            let steering = Steering()
            steering.start()
            // A still phone never counts against the gimbal.
            steering.run(4)
            #expect(steering.control.steering && steering.host.driving)
            steering.run(1.25, yaw: 12)
            #expect(steering.control.steering)
            steering.run(1, yaw: 12)
            #expect(!steering.control.active && !steering.host.driving)
            #expect(steering.control.refusal == .notFollowing)
            #expect(steering.host.log.last == "steer stopped: notFollowing")
        }

        /// A gimbal takes its time over a large turn. Only one that never moved ends the run.
        @Test func aWideGapEndsOnlyARunWhoseGimbalNeverMoved() {
            let steering = Steering()
            steering.start()
            // The first look is the grip the turn counts from.
            steering.run(0.125)
            steering.run(3, yaw: 40)
            #expect(!steering.control.active && steering.control.refusal == .notFollowing)

            steering.start()
            steering.run(0.125)
            for _ in 0..<16 {
                steering.run(0.125, yaw: 40)
                steering.host.teachFeedback?.yawDeg += 1.5
            }
            #expect(steering.control.steering && steering.host.driving)
        }

        /// The gimbal gets the sample that just arrived, at the pace the host asked for.
        @Test func aSampleSteersWithoutWaitingForThePump() throws {
            let steering = Steering()
            steering.start()
            steering.run(0.125)
            let sent = steering.host.targets.count
            steering.sample(after: 0.035, yaw: 1)
            #expect(steering.host.targets.count == sent + 1)
            #expect(try #require(steering.host.targets.last).yawDeg > 0)
            steering.sample(after: 0.0167, yaw: 1.5)
            #expect(steering.host.targets.count == sent + 1)
            steering.sample(after: 0.0167, yaw: 2)
            #expect(steering.host.targets.count == sent + 2)
        }

        @Test func aGimbalThatFollowsKeepsSteering() throws {
            let steering = Steering()
            steering.start()
            // The first look is the grip the turn counts from.
            steering.run(0.125)
            for _ in 0..<40 {
                steering.run(0.125, yaw: 30)
                let target = try #require(steering.host.targets.last)
                let live = try #require(steering.host.teachFeedback)
                steering.host.teachFeedback?.yawDeg += (target.yawDeg - live.yawDeg) / 2
            }
            #expect(steering.control.steering && steering.host.driving)
            #expect(try #require(steering.host.teachFeedback).yawDeg > 25)
        }

        @Test func closingTheCardEndsTheRunAndForgetsWhatItSaid() {
            let steering = Steering()
            steering.start()
            steering.run(0.25)
            steering.control.closeCard()
            #expect(!steering.control.active && !steering.host.driving && steering.control.status.isEmpty)
            steering.host.refuse(.mode(.fpv))
            steering.start()
            steering.control.closeCard()
            #expect(steering.control.refusal == nil && steering.control.status.isEmpty)
        }

        @Test func aRunThatEndsByItselfNamesTheGate() {
            let steering = Steering()
            steering.start()
            steering.run(0.25)
            steering.host.refuse(.mode(.directionLock))
            steering.run(0.125)
            #expect(!steering.control.active && steering.control.refusal == .mode(.directionLock))
            // The host ends the run itself when the camera reports the mode first.
            steering.host.ready()
            steering.start()
            steering.run(0.25)
            steering.host.refuse(.mode(.fpv))
            steering.control.interrupt()
            #expect(!steering.control.active && steering.control.refusal == .mode(.fpv))
            // The operator's own Stop says Stopped.
            steering.host.ready()
            steering.start()
            steering.run(0.25)
            steering.control.cancel()
            #expect(steering.control.status == "Stopped" && steering.control.refusal == nil)
        }

        @Test func selfieAndPreviewMirrorOnlyReversePhonePan() throws {
            let host = Host()
            let live = try #require(host.teachFeedback)
            for selfie in [false, true] {
                for mirror in [false, true] {
                    var engine = TeachRepeat(capabilities: try #require(host.motionCapabilities))
                    let invert = GimbalStick.liveInvertPan(poseInvert: selfie, assistMirror: mirror)
                    var aim = TeachRepeatController.PhoneAim()
                    let forward = aim.look(x: 0, y: 1, z: 0, at: 0, invertPan: invert)
                    let neutral = try #require(forward)
                    try #require(engine.steer(at: 0, live: live, phone: neutral) == true)
                    let turn = aim.look(x: 0.03, y: 1, z: 0.02, at: 0.125, invertPan: invert)
                    let pose = engine.tick(at: 0.125, live: live, phone: turn)
                    let target = try #require(pose)
                    #expect((target.yawDeg > 0) == (selfie == mirror))
                    #expect(target.pitchDeg > 0)
                }
            }
        }

        @Test func tiltingThroughVerticalHoldsPanUntilHeadingIsReliable() throws {
            let host = Host()
            var live = try #require(host.teachFeedback)
            var aim = TeachRepeatController.PhoneAim()
            var engine = TeachRepeat(capabilities: try #require(host.motionCapabilities))
            let flat = aim.look(x: 0, y: 0, z: -1, at: 0, invertPan: false)
            #expect(flat == nil)
            let start = aim.look(x: 0, y: 0.2, z: -0.98, at: 0, invertPan: false)
            let neutral = try #require(start)
            try #require(engine.steer(at: 0, live: live, phone: neutral) == true)
            for (index, north) in [0.05, 0, -0.12, -0.2].enumerated() {
                let time = Double(index + 1) * 0.125
                let phone = aim.look(x: 0, y: north, z: -1, at: time, invertPan: false)
                let target = engine.tick(at: time, live: live, phone: phone)
                live = try #require(target)
                #expect(live.yawDeg == 0)
                if north == 0 { #expect(live.pitchDeg < 0) }
            }
            let turn = aim.look(x: -0.01, y: -0.2, z: -1, at: 0.625, invertPan: false)
            let resumed = engine.tick(at: 0.625, live: live, phone: turn)
            let pan = try #require(resumed)
            #expect(pan.yawDeg > 0)
            let late = aim.look(x: 0, y: 0, z: -1, at: 0.875, invertPan: false)
            #expect(late == nil)
            #expect(engine.tick(at: 0.875, live: live, phone: late) == nil)
            #expect(engine.phase == .stopped)
        }

        @Test func playbackWaitsForTrackingAndAConfirmedTurnAfterTheDelay() throws {
            let domain = "SIMULATED.turn.\(UUID().uuidString)"
            let storage = try #require(UserDefaults(suiteName: domain))
            defer { storage.removePersistentDomain(forName: domain) }
            let host = Host()
            var engine = TeachRepeat(capabilities: try #require(host.motionCapabilities))
            let first = try #require(host.teachFeedback)
            try #require(engine.teach(at: 0, live: first, phone: .init(yaw: 0, pitch: 0, at: 0)) == true)
            let saved = engine.save(at: 0.25, live: first)
            let move = try #require(saved)
            storage.set(try JSONEncoder().encode(move), forKey: "test.moves.\(host.camera.uuidString)")

            var time = 0.0
            let control = TeachRepeatController(storage: storage, keyPrefix: "test.moves.", uptime: { time })
            host.teachController = control
            host.motionSubjectTracking = true
            control.start(host, mode: .play)
            #expect(!control.active && !host.driving)
            host.motionSubjectTracking = false
            host.turnReady = false
            control.start(host, mode: .play, delay: 1, remote: true)
            control.rightStickButton(down: true, canDrive: true)
            for i in 1...3 {
                time = Double(i) / 4
                control.tick()
            }
            #expect(host.turns.isEmpty && !host.driving)
            for i in 4...7 {
                time = Double(i) / 4
                control.tick()
            }
            #expect(host.turns == [false] && !host.driving && control.active)
            host.turnReady = true
            time = 2
            control.tick()
            #expect(host.driving && host.targets.first == first)
            control.cancel()

            host.turnReady = false
            control.start(host, mode: .play)
            control.tick()
            #expect(host.turns == [false, false])
            control.cancel()
            host.turnReady = true
            #expect(!control.active && !host.driving)
        }

        @Test func videoConfirmationStopsSteeringAndKeepsTheTakeUntilSaveOrCancel() throws {
            let domain = "SIMULATED.record.\(UUID().uuidString)"
            let storage = try #require(UserDefaults(suiteName: domain))
            defer { storage.removePersistentDomain(forName: domain) }
            let host = Host()
            var time = 0.0
            let control = TeachRepeatController(storage: storage, keyPrefix: "take.", uptime: { time })
            host.teachController = control
            func capture(until yaw: Double) {
                control.start(host, mode: .teach) { receive in
                    receive(.init(x: 0, y: 1, z: 0), time)
                    return nil
                }
                control.tick()
                time += 0.25
                host.teachFeedback = .init(yawDeg: yaw, pitchDeg: 0, zoom: 1)
                control.prepareForRecordConfirmation()
                #expect(!host.driving && control.awaitingSave)
                time += 10
            }
            capture(until: 2)
            #expect(control.saved == nil)
            control.save()
            let first = try #require(control.saved)
            #expect(first.duration == 0.25)
            capture(until: 4)
            control.cancel()
            control.selectCamera(nil)
            control.selectCamera(host.camera)
            #expect(control.saved == first && !control.active)
        }

        @Test func aSavedMoveRequiresAFreshRightStickClickAndStopsOnTheNextClick() throws {
            let domain = "SIMULATED.teach.\(UUID().uuidString)"
            let storage = try #require(UserDefaults(suiteName: domain))
            defer { storage.removePersistentDomain(forName: domain) }
            let host = Host()
            var engine = TeachRepeat(capabilities: try #require(host.motionCapabilities))
            let first = try #require(host.teachFeedback)
            try #require(engine.teach(at: 0, live: first, phone: .init(yaw: 0, pitch: 0, at: 0)) == true)
            let saved = engine.save(at: 0.25, live: .init(yawDeg: 5, pitchDeg: 0, zoom: 1))
            let move = try #require(saved)
            storage.set(try JSONEncoder().encode(move), forKey: "test.moves.\(host.camera.uuidString)")

            let control = TeachRepeatController(storage: storage, keyPrefix: "test.moves.", uptime: { 10 })
            host.teachController = control
            control.selectCamera(UUID())
            #expect(control.saved == nil)
            control.selectCamera(host.camera)
            #expect(control.saved == move)
            control.start(host, mode: .play, remote: true)
            control.prepareForRecordConfirmation()
            control.rightStickButton(down: true, canDrive: true)
            #expect(!control.active && !host.driving && control.saved == move)
            control.rightStickButton(down: false, canDrive: true)

            control.rightStickButton(down: true, canDrive: false)
            control.start(host, mode: .play, remote: true)
            control.rightStickButton(down: true, canDrive: true)
            #expect(control.active && !host.driving && host.targets.isEmpty)
            control.rightStickButton(down: false, canDrive: true)
            control.rightStickButton(down: true, canDrive: true)
            control.rightStickButton(down: true, canDrive: true)
            #expect(control.active && host.driving && host.targets.first == first)
            control.rightStickButton(down: false, canDrive: true)
            control.rightStickButton(down: true, canDrive: false)
            #expect(!control.active && !host.driving)

            control.start(host, mode: .play, delay: 3, remote: true)
            control.rightStickButton(down: false, canDrive: true)
            control.rightStickButton(down: true, canDrive: true)
            #expect(control.active && !host.driving)
            control.remoteDisconnected()
            control.rightStickButton(down: false, canDrive: true)
            control.rightStickButton(down: true, canDrive: true)
            #expect(!control.active && !host.driving)
        }
    }
#endif
