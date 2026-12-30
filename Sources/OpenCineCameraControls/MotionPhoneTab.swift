#if os(iOS)
    import GameController
    import MonitorUI
    import SwiftUI

    extension TeachRepeatHost {
        /// A right stick that clicks can start an armed path.
        var hasRemoteStick: Bool {
            gamepadConnected && GCController.controllers().compactMap(\.extendedGamepad)
                .first?.rightThumbstickButton != nil
        }
    }

    /// The Phone tab's settings: the saved path and when it starts. Nothing here moves the gimbal.
    struct MotionSavedPath: View {
        let controller: TeachRepeatController
        let host: any TeachRepeatHost
        @Environment(\.motionControlCanInteract) private var canInteract

        var body: some View {
            if let saved = controller.saved {
                MonitorInspectorCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("Saved path", bundle: .module).accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 0)
                            let seconds = String(format: "%.1f", saved.duration)
                            Text(saved.changesZoom ? localized("\(seconds) s with zoom") : localized("\(seconds) s"))
                                .monospacedDigit()
                                .accessibilityIdentifier("motion.teach.saved")
                        }
                        .font(MonitorTheme.font(13, weight: .semibold))
                        .foregroundStyle(MonitorTheme.text)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Start delay", bundle: .module)
                            MonitorCaptureTabs(
                                options: [0, 3, 5, 10, 20], selection: controller.delay,
                                title: { $0 == 0 ? localized("Now") : localized("\($0) s") },
                                identifier: { "motion.teach.delay.\($0)" },
                                accessibilityValue: { _ in localized("Start delay") }
                            ) { seconds in
                                if canInteract() { controller.delay = seconds }
                            }
                        }
                        if host.hasRemoteStick {
                            Text("Arm R3, then click the right stick to start. Click again to stop.", bundle: .module)
                        }
                        Text("Saving a new path replaces this one.", bundle: .module)
                    }
                    .font(MonitorTheme.font(11))
                    .foregroundStyle(MonitorTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    /// The Phone tab's buttons. At most three, and Stop is always the last one.
    struct MotionPhoneActions<Palette: LiveChromePalette>: View {
        let controller: TeachRepeatController
        let host: any TeachRepeatHost
        @Environment(\.scenePhase) private var scenePhase

        var body: some View {
            if controller.active {
                if controller.steering || (controller.teaching && !controller.awaitingSave) {
                    action(localized("Recenter"), "center", perform: controller.center)
                }
                if controller.steering {
                    action(localized("Save path"), "start", .primary, perform: controller.recordSteering)
                } else if controller.teaching {
                    action(controller.saveTitle, "save", .primary, perform: controller.save)
                }
                action(
                    controller.showsCancel ? localized("Cancel") : localized("Stop"), "stop",
                    controller.showsCancel ? .plain : .stop, perform: controller.cancel)
            } else if controller.switching {
                action(localized("Stop"), "stop", .stop, perform: controller.cancel)
            } else if host.motionSubjectTracking {
                action(localized("Stop Tracking"), "stopTracking", .primary, perform: host.stopMotionSubjectTracking)
            } else if controller.refusal?.offersFollow == true {
                action(localized("Steer"), "steer") { controller.start(host, mode: .steer) }
                action(controller.followTitle, "follow", .primary) { controller.switchToFollow(host) }
            } else {
                if controller.saved != nil {
                    if host.hasRemoteStick {
                        action(localized("Arm R3"), "arm") {
                            controller.start(host, mode: .play, delay: controller.delay, remote: true)
                        }
                    }
                    action(localized("Play path"), "play") {
                        controller.start(host, mode: .play, delay: controller.delay)
                    }
                }
                action(localized("Steer"), "steer", .primary) { controller.start(host, mode: .steer) }
            }
        }

        private func action(
            _ title: String, _ id: String, _ kind: MotionActionButton<Palette>.Kind = .plain,
            perform: @escaping () -> Void
        ) -> some View {
            MotionActionButton<Palette>(title: title, id: "motion.teach.\(id)", kind: kind) {
                if scenePhase == .active { perform() }
            }
        }
    }
#endif
