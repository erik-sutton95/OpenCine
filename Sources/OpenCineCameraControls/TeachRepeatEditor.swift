#if os(iOS)
    import GameController
    import MonitorUI
    import SwiftUI

    /// A compact live-view control while the phone drives the head, keeping Stop
    /// on the picture and the existing zoom and stick controls within reach.
    struct TeachRepeatEditor<Palette: LiveChromePalette>: View {
        let controller: TeachRepeatController
        let host: any TeachRepeatHost
        let hapticsEnabled: Bool
        let maximumHeight: CGFloat
        let back: () -> Void
        let close: () -> Void
        @Environment(\.motionControlCanInteract) private var canInteract
        @Environment(\.scenePhase) private var scenePhase
        @State private var delay = 0

        private var hasRemote: Bool {
            host.gamepadConnected && GCController.controllers().compactMap(\.extendedGamepad)
                .first?.rightThumbstickButton != nil
        }

        var body: some View {
            VStack(spacing: 10) {
                if !controller.active {
                    HStack {
                        Button(localized("Waypoints")) { if canInteract() { back() } }
                            .frame(minHeight: 44)
                            .buttonStyle(.monitorTapTarget)
                            .foregroundStyle(Palette.accent)
                        Spacer()
                        Text(LiveGimbalCopy.phoneControl)
                        Spacer()
                        LiveCloseButton<Palette>(action: { if canInteract() { close() } }, size: 30)
                    }
                    ScrollView {
                        options
                    }
                    .frame(height: min(212, max(50, maximumHeight - 140)))
                }
                if host.motionSubjectTracking && !controller.active {
                    Text("Subject tracking is controlling the gimbal.", bundle: .module)
                } else if !controller.status.isEmpty {
                    MotionStatusLine<Palette>(controller: controller, hapticsEnabled: hapticsEnabled)
                }
                HStack(spacing: 8) {
                    if controller.active {
                        if controller.steering {
                            action(localized("Recenter"), "center", controller.center)
                            action(LiveGimbalCopy.recordMove, "start", controller.recordSteering, primary: true)
                        } else if controller.teaching {
                            if !controller.awaitingSave { action(localized("Recenter"), "center", controller.center) }
                            action(controller.saveTitle, "save", controller.save, primary: true)
                        }
                        action(controller.showsCancel ? localized("Cancel") : localized("Stop"), "stop", controller.cancel)
                    } else if controller.switching {
                        action(localized("Stop"), "stop", controller.cancel)
                    } else if host.motionSubjectTracking {
                        action(localized("Stop Tracking"), "stopTracking", host.stopMotionSubjectTracking, primary: true)
                    } else if controller.refusal?.offersFollow == true {
                        action(localized("Steer"), "steer", { controller.start(host, mode: .steer) })
                        action(controller.followTitle, "follow", { controller.switchToFollow(host) }, primary: true)
                    } else {
                        action(localized("Steer"), "steer", { controller.start(host, mode: .steer) }, primary: true)
                        action(LiveGimbalCopy.recordMove, "start", { controller.start(host, mode: .teach) })
                        if controller.saved != nil {
                            action(localized("Play Move"), "play", { controller.start(host, mode: .play, delay: delay) })
                            if hasRemote {
                                action(localized("Arm R3"), "arm", {
                                    controller.start(host, mode: .play, delay: delay, remote: true)
                                })
                            }
                        }
                    }
                }
            }
            .font(MonitorTheme.font(13, weight: .semibold))
            .foregroundStyle(Palette.text)
            .padding(14)
            .monitorGlass(in: RoundedRectangle(cornerRadius: 16), density: .expanded)
            .contentShape(Rectangle())
            .onChange(of: host.connectedCameraID, initial: true) { _, id in controller.selectCamera(id) }
            .onChange(of: scenePhase) { _, phase in if phase != .active { controller.cancel() } }
            .onDisappear { controller.cancel(); controller.showsPhoneControls = false }
        }

        private var options: some View {
            VStack(alignment: .leading, spacing: 10) {
                Text("Hold the phone steady, then turn or tilt to steer. Record Move saves the path. Start video REC separately.", bundle: .module)
                if let saved = controller.saved {
                    let seconds = String(format: "%.1f", saved.duration)
                    Text(saved.changesZoom ? localized("Saved · \(seconds) s with zoom") : localized("Saved · \(seconds) s"))
                        .foregroundStyle(Palette.text)
                    Text("Stop & Save replaces this move.", bundle: .module)
                    MonitorCaptureTabs(
                        options: [0, 3, 5, 10, 20], selection: delay,
                        title: { $0 == 0 ? localized("Now") : localized("\($0) s") },
                        identifier: { "motion.teach.delay.\($0)" },
                        accessibilityValue: { _ in localized("Start delay") }
                    ) { seconds in
                        if canInteract() { delay = seconds }
                    }
                    Text(hasRemote
                        ? localized("Arm, then click the right stick to start. Click again to stop.")
                        : localized("Connect a gamepad with a right stick button for remote start."))
                }
            }
            .font(MonitorTheme.font(12))
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
        }

        private func action(
            _ title: String, _ id: String, _ perform: @escaping () -> Void, primary: Bool = false
        ) -> some View {
            Button {
                guard canInteract(), scenePhase == .active else { return }
                perform()
            } label: {
                Text(title)
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.monitorTapTarget)
            .foregroundStyle(primary ? Palette.onAccent : Palette.text)
            .background(primary ? Palette.accent : Palette.glassBright, in: Capsule())
            .accessibilityIdentifier("motion.teach.\(id)")
        }
    }
#endif
