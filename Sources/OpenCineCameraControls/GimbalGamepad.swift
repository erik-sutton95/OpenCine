#if os(iOS)
    import CoreHaptics
    import GameController
    import OpenCineCameraVocabulary
    import UIKit

    /// What the gamepad drives beyond the stick: zoom, the mapped buttons and the connection note.
    @MainActor
    public protocol GimbalGamepadHost: GimbalStickHost {
        var gamepadConnected: Bool { get set }
        /// The operator holds a pad stick.
        var gimbalPadHeld: Bool { get set }
        /// Live, controllable and free of locks, media browsing, cover panels and chrome editing.
        var gamepadCanDrive: Bool { get }
        var gimbalGamepadStick: GamepadGimbalStick { get }
        var controlNote: String? { get set }
        func handleGamepadAction(_ action: GamepadOperatorAction)
        var zoomReadout: Double { get }
        var zoomMax: Double { get }
        var zoomColorHopPending: Bool { get }
        func updateZoomPinch(magnification: Double)
        func endZoomPinch()
    }

    /// Live-monitor gamepad: discussion #159 map. Selected stick gimbal, L2/R2 analog
    /// zoom, L1/R1 zoom-chip, Cross records, Circle recenters, Square 180,
    /// Triangle tracks, D-pad ISO/shutter.
    @MainActor
    public final class GimbalGamepadBridge<Host: GimbalGamepadHost> {
        private weak var model: Host?
        private var observers: [NSObjectProtocol] = []
        private var padActive = false
        // Compared only while the pad drives, and the first poll sets it.
        private var lastStick = GamepadGimbalStick.parse(nil)
        private var zoomActive = false
        private var zoomAnchor = 1.0
        private var zoomCurrent = 1.0
        private var zoomY = 0.0
        private var zoomPump: Task<Void, Never>?
        private var input = GamepadInputGate()
        private var haptics: GamepadLimitHaptics?
        /// The pad whose changes the handler reports; read on the main actor only.
        private weak var boundPad: GCExtendedGamepad?

        public init() {}

        public func attach(model: Host) {
            detach()
            self.model = model
            let center = NotificationCenter.default
            observers = [
                center.addObserver(
                    forName: .GCControllerDidConnect, object: nil, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.bindControllers() }
                },
                center.addObserver(
                    forName: .GCControllerDidDisconnect, object: nil, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.bindControllers() }
                },
            ]
            bindControllers()
        }

        public func detach() {
            (model as? any TeachRepeatHost)?.teachController?.remoteDisconnected()
            noteBlocked()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            for controller in GCController.controllers() {
                controller.extendedGamepad?.valueChangedHandler = nil
            }
            boundPad = nil
            haptics?.detach()
            haptics = nil
            model?.gamepadConnected = false
            model = nil
            input = GamepadInputGate()
        }

        public func noteBlocked() {
            if let boundPad { handle(boundPad, snapshot: true) }
            else { restControls() }
        }

        private func restControls() {
            if padActive {
                padActive = false
                model?.gimbalPadHeld = false
                model?.endGimbalStick()
            }
            stopZoomPump()
            if zoomActive {
                zoomActive = false
                model?.endZoomPinch()
            }
        }

        public func pulseLimit(
            _ contact: GimbalLimitWatch.Contact, panSign: Double, tiltSign: Double, enabled: Bool
        ) {
            guard enabled, !contact.isEmpty else { return }
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            haptics?.pulse(contact: contact, panSign: panSign, tiltSign: tiltSign)
        }

        private var canDrive: Bool { model?.gamepadCanDrive ?? false }

        private func bindControllers() {
            let controller = GCController.controllers().first(where: { $0.extendedGamepad != nil })
            let gamepad = controller?.extendedGamepad
            if gamepad == nil || boundPad !== gamepad {
                (model as? any TeachRepeatHost)?.teachController?.remoteDisconnected()
            }
            restControls()
            input = GamepadInputGate()
            haptics?.detach()
            haptics = controller.map(GamepadLimitHaptics.init)
            for item in GCController.controllers() {
                item.extendedGamepad?.valueChangedHandler = nil
            }
            let connected = gamepad != nil
            if connected != model?.gamepadConnected {
                model?.gamepadConnected = connected
                if let model {
                    model.controlNote = connected ? localized("Gamepad connected") : localized("Gamepad disconnected")
                }
            }
            boundPad = gamepad
            guard let gamepad else {
                noteBlocked()
                return
            }
            // Pin the callback queue instead of relying on GameController's default, and hand it a
            // handler without actor isolation (GimbalGamepadCallback): the PI-3P / PI-3N crash class.
            controller?.handlerQueue = .main
            gamepad.valueChangedHandler = GimbalGamepadCallback.valueChanged { [weak self] in
                self?.handleBoundPad()
            }
            handle(gamepad, snapshot: true)
        }

        private func handleBoundPad() {
            guard let boundPad else { return }
            handle(boundPad)
        }

        private func handle(_ pad: GCExtendedGamepad, snapshot: Bool = false) {
            guard let model else { return }
            let r3 = pad.rightThumbstickButton?.isPressed == true
            var buttons: [GamepadOperatorAction] = []
            if pad.buttonA.isPressed { buttons.append(GamepadOperatorMap.face(.a)) }
            if pad.buttonB.isPressed { buttons.append(GamepadOperatorMap.face(.b)) }
            if pad.buttonX.isPressed { buttons.append(GamepadOperatorMap.face(.x)) }
            if pad.buttonY.isPressed { buttons.append(GamepadOperatorMap.face(.y)) }
            if pad.leftShoulder.isPressed { buttons.append(GamepadOperatorMap.shoulder(.left)) }
            if pad.rightShoulder.isPressed { buttons.append(GamepadOperatorMap.shoulder(.right)) }
            if pad.dpad.up.isPressed { buttons.append(GamepadOperatorMap.dpad(.up)) }
            if pad.dpad.down.isPressed { buttons.append(GamepadOperatorMap.dpad(.down)) }
            if pad.dpad.left.isPressed { buttons.append(GamepadOperatorMap.dpad(.left)) }
            if pad.dpad.right.isPressed { buttons.append(GamepadOperatorMap.dpad(.right)) }
            let stick = model.gimbalGamepadStick
            let axes = stick.axes(
                leftX: Double(pad.leftThumbstick.xAxis.value),
                leftY: Double(pad.leftThumbstick.yAxis.value),
                rightX: Double(pad.rightThumbstick.xAxis.value),
                rightY: Double(pad.rightThumbstick.yAxis.value))
            let enabled = !snapshot && canDrive
            let commands = input.sample(
                buttons: buttons, stick: stick, x: axes.x, y: axes.y,
                leftTrigger: Double(pad.leftTrigger.value), rightTrigger: Double(pad.rightTrigger.value),
                canDrive: enabled)
            guard enabled else {
                (model as? any TeachRepeatHost)?.teachController?.rightStickButton(down: r3, canDrive: false)
                restControls()
                return
            }
            for action in commands.actions { model.handleGamepadAction(action) }

            if GamepadGimbalStick.restHeldMotion(from: lastStick, to: stick, driving: padActive) {
                padActive = false
                model.gimbalPadHeld = false
                model.endGimbalStick()
            }
            lastStick = stick
            if !commands.driveStick {
                if padActive {
                    padActive = false
                    model.gimbalPadHeld = false
                    model.endGimbalStick()
                }
            } else {
                padActive = true
                // Per controller poll: AppRoot observes gimbalAnalogHeld, so an
                // unchanged write re-evaluated the root body at the poll rate.
                if !model.gimbalPadHeld { model.gimbalPadHeld = true }
                model.updateGimbalStick(x: axes.x, y: axes.y, mapping: .defaults)
            }

            zoomY = commands.zoom
            if GimbalStick.linearThrow(zoomY) == 0 {
                stopZoomPump()
                if zoomActive {
                    zoomActive = false
                    model.endZoomPinch()
                }
            } else {
                if !zoomActive {
                    zoomAnchor = model.zoomReadout
                    zoomCurrent = zoomAnchor
                    zoomActive = true
                }
                startZoomPump()
            }
            // Handle a manual stick or zoom takeover before a simultaneous R3 press.
            (model as? any TeachRepeatHost)?.teachController?.rightStickButton(
                down: r3, canDrive: !padActive && !zoomActive)
        }

        private func startZoomPump() {
            guard zoomPump == nil else { return }
            zoomPump = Task { @MainActor [weak self] in
                let delay = Duration.milliseconds(
                    Int((CamFov.zoomStepInterval * 1_000).rounded(.up)))
                self?.applyZoom(dt: CamFov.zoomStepInterval)
                var last = Date()
                while !Task.isCancelled {
                    try? await Task.sleep(for: delay)
                    guard let self, !Task.isCancelled else { return }
                    let now = Date()
                    let dt = now.timeIntervalSince(last)
                    last = now
                    self.applyZoom(dt: dt)
                }
            }
        }

        private func stopZoomPump() {
            zoomPump?.cancel()
            zoomPump = nil
        }

        private func applyZoom(dt: TimeInterval) {
            guard zoomActive, let model, canDrive else {
                stopZoomPump()
                if zoomActive {
                    zoomActive = false
                    model?.endZoomPinch()
                }
                return
            }
            if model.zoomColorHopPending {
                let mag = zoomCurrent / max(zoomAnchor, CamFov.minFactor)
                model.updateZoomPinch(magnification: mag)
                return
            }
            zoomCurrent = CamFov.zoomStep(
                current: zoomCurrent, y: zoomY, dt: dt, max: model.zoomMax)
            let mag = zoomCurrent / max(zoomAnchor, CamFov.minFactor)
            model.updateZoomPinch(magnification: mag)
        }
    }

    /// GameController runs `valueChangedHandler` on the controller's `handlerQueue`. A closure
    /// formed inside main-actor code is main-actor isolated in Swift 6, and its entry check traps
    /// when any other queue calls it (PI-3P, PI-3N). This handler is formed outside the actor: it
    /// runs `body` at once on the main thread (the pinned queue) and hops there from any other.
    enum GimbalGamepadCallback {
        nonisolated static func valueChanged(
            _ body: @escaping @MainActor @Sendable () -> Void
        ) -> GCExtendedGamepadValueChangedHandler {
            { _, _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { body() }
                } else {
                    Task { @MainActor in body() }
                }
            }
        }
    }

    @MainActor
    private final class GamepadLimitHaptics {
        private var defaultEngine: CHHapticEngine?
        private var leftEngine: CHHapticEngine?
        private var rightEngine: CHHapticEngine?

        init(controller: GCController) {
            guard let device = controller.haptics else { return }
            defaultEngine = start(device.createEngine(withLocality: .default))
            leftEngine = start(device.createEngine(withLocality: .leftHandle))
            rightEngine = start(device.createEngine(withLocality: .rightHandle))
        }

        public func detach() {
            defaultEngine?.stop(completionHandler: nil)
            leftEngine?.stop(completionHandler: nil)
            rightEngine?.stop(completionHandler: nil)
            defaultEngine = nil
            leftEngine = nil
            rightEngine = nil
        }

        func pulse(contact: GimbalLimitWatch.Contact, panSign: Double, tiltSign: Double) {
            if contact.contains(.pan) {
                if panSign < 0 {
                    play(on: leftEngine ?? defaultEngine)
                } else {
                    play(on: rightEngine ?? defaultEngine)
                }
            }
            if contact.contains(.tilt) {
                play(on: defaultEngine)
            }
        }

        private func start(_ engine: CHHapticEngine?) -> CHHapticEngine? {
            guard let engine else { return nil }
            engine.playsHapticsOnly = true
            engine.isAutoShutdownEnabled = true
            do {
                try engine.start()
                return engine
            } catch {
                return nil
            }
        }

        private func play(on engine: CHHapticEngine?) {
            guard let engine else { return }
            let event = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.85),
                ], relativeTime: 0)
            do {
                try engine.start()
                let player = try engine.makePlayer(
                    with: CHHapticPattern(events: [event], parameters: []))
                try player.start(atTime: 0)
            } catch {}
        }
    }
#endif
