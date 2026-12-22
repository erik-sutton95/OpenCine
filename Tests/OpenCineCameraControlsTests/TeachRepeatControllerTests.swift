#if os(iOS)
    import Foundation
    import OpenCineCameraVocabulary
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
