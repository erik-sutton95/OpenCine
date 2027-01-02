import OpenCineMedia
import Testing

@testable import OpenCineCameraVocabulary

@Suite struct GamepadOperatorTests {
    @Test func discussion159FaceShoulderAndDpad() {
        #expect(GamepadOperatorMap.face(.a) == .record)
        #expect(GamepadOperatorMap.face(.b) == .recenter)
        #expect(GamepadOperatorMap.face(.x) == .flip)
        #expect(GamepadOperatorMap.face(.y) == .track)
        #expect(GamepadOperatorMap.shoulder(.left) == .zoomChipOut)
        #expect(GamepadOperatorMap.shoulder(.right) == .zoomChipIn)
        #expect(GamepadOperatorMap.dpad(.up) == .isoUp)
        #expect(GamepadOperatorMap.dpad(.down) == .isoDown)
        #expect(GamepadOperatorMap.dpad(.left) == .shutterOpen)
        #expect(GamepadOperatorMap.dpad(.right) == .shutterClose)
    }

    @Test func bindingAndBlockedPollsRequireReleaseBeforeAnyTakeover() {
        var gate = GamepadInputGate()
        let held: [GamepadOperatorAction] = [.record, .recenter, .flip, .track, .zoomChipOut,
            .zoomChipIn, .isoUp, .isoDown, .shutterOpen, .shutterClose]
        func poll(_ buttons: [GamepadOperatorAction], _ x: Double, _ l: Double, _ r: Double,
                  enabled: Bool = true, stick: GamepadGimbalStick = .left)
            -> (actions: [GamepadOperatorAction], driveStick: Bool, zoom: Double) {
            gate.sample(buttons: buttons, stick: stick, x: x, y: 0, leftTrigger: l, rightTrigger: r,
                        canDrive: enabled)
        }
        for _ in 0..<2 {
            let first = poll(held, 1, 1, 1, enabled: false)
            #expect(first.actions.isEmpty && !first.driveStick && first.zoom == 0)
            let stillHeld = poll(held, 0.6, 0, 1)
            #expect(stillHeld.actions.isEmpty && !stillHeld.driveStick && stillHeld.zoom == 0)
            _ = poll([], 0, 0, 0)
            let fresh = poll(held, 1, 0, 1)
            #expect(fresh.actions == held && fresh.driveStick && fresh.zoom == 1)
            #expect(poll(held, 1, 0, 1).actions.isEmpty)
            #expect(!poll(held, 1, 0, 0, stick: .right).driveStick)
        }
    }

    @Test func gimbalStickDefaultsLeftAndIgnoresTheOtherAxes() {
        #expect(GamepadGimbalStick.default == .left)
        #expect(GamepadGimbalStick.parse(nil) == .left)
        #expect(GamepadGimbalStick.parse("") == .left)
        #expect(GamepadGimbalStick.parse("right") == .right)
        #expect(GamepadGimbalStick.fromLabel("Right") == .right)
        #expect(GamepadGimbalStick.fromLabel("Left") == .left)
        let left = GamepadGimbalStick.left.axes(leftX: 0.8, leftY: -0.2, rightX: -1, rightY: 1)
        #expect(left.x == 0.8)
        #expect(left.y == -0.2)
        let right = GamepadGimbalStick.right.axes(leftX: 0.8, leftY: -0.2, rightX: -1, rightY: 1)
        #expect(right.x == -1)
        #expect(right.y == 1)
        #expect(GamepadGimbalStick.restHeldMotion(from: .left, to: .right, driving: true))
        #expect(!GamepadGimbalStick.restHeldMotion(from: .left, to: .left, driving: true))
        #expect(!GamepadGimbalStick.restHeldMotion(from: .left, to: .right, driving: false))
    }

    /// A rate and a speed from two moments are no angle: while a change settles the HUD holds the
    /// operator's angle (owner 2026-10-20, "42°" flashed during a 4K30/4K120 change).
    @Test func shutterHudHoldsThePreferredAngleWhileSettling() {
        let luna = [1000, 500, 250, 125, 60, 50]
        #expect(GamepadShutterSync.angleLabel(denom: 250, fps: 30, available: luna, preferredAngle: 180) == "45°")
        #expect(GamepadShutterSync.angleLabel(denom: 250, fps: 30, available: luna, preferredAngle: 180,
            settling: true) == "180°")
        #expect(GamepadShutterSync.angleLabel(denom: 60, fps: 120, available: luna, preferredAngle: 180,
            settling: true) == "180°")
        #expect(GamepadShutterSync.angleLabel(denom: 250, fps: 120, available: luna, preferredAngle: 180) == "180°")
    }

    @Test func shutterHudUsesLiveDenomWhenPreferredDoesNotMap() throws {
        let available = [24, 48, 50, 60, 120]
        #expect(
            GamepadShutterSync.angleLabel(
                denom: 48, fps: 24, available: available, preferredAngle: 180) == "180°")
        #expect(
            GamepadShutterSync.angleLabel(
                denom: 120, fps: 24, available: available, preferredAngle: 180) == "72°")
        #expect(
            GamepadShutterSync.shouldPersistPreferredAngle(
                usesAngle: true, isPhoto: false, expoIsAuto: false))
        #expect(
            !GamepadShutterSync.shouldPersistPreferredAngle(
                usesAngle: true, isPhoto: true, expoIsAuto: false))
        #expect(
            !GamepadShutterSync.shouldPersistPreferredAngle(
                usesAngle: true, isPhoto: false, expoIsAuto: true))
        let speedStops = [16_000, 120, 60, 50, 48, 24]
        #expect(CamCapShutter.steppedDenom(from: 48, steps: 1, available: speedStops) == 24)
        #expect(CamCapShutter.steppedDenom(from: 48, steps: -1, available: speedStops) == 50)
        let next = CamCapShutter.steppedDenom(from: 48, steps: -1, available: speedStops) ?? 0
        let synced = try #require(GamepadShutterSync.preferredAngle(afterDenom: next, fps: 24))
        #expect(synced == 172)
        // MULTI-03 F4: an unknown rate persists nothing and the HUD keeps the preferred angle.
        #expect(GamepadShutterSync.preferredAngle(afterDenom: next, fps: 0) == nil)
        #expect(
            GamepadShutterSync.angleLabel(
                denom: 120, fps: 0, available: available, preferredAngle: 180) == "180°")
        #expect(
            GamepadShutterSync.angleLabel(
                denom: next, fps: 24, available: speedStops, preferredAngle: synced) == "172°")
        #expect(
            ShutterAngle.denom(degrees: synced, fps: 60)
                != ShutterAngle.denom(degrees: 180, fps: 60))
    }
}
