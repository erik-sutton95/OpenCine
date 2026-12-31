#if os(iOS)
    import MonitorUI
    import SwiftUI

    /// The buttons while the phone steers or a saved path plays: one slim column at the left of the
    /// picture that can be dragged anywhere. The card is away, so the picture stays in view. Stop is
    /// always the last button.
    struct MotionSteerStack<Palette: LiveChromePalette>: View {
        let controller: TeachRepeatController
        /// True when the room for the status is on the right of the column.
        let statusTrailing: Bool
        @Environment(\.scenePhase) private var scenePhase
        @Environment(\.motionControlCanInteract) private var canInteract
        @State private var showsHint = true

        private enum Kind { case plain, primary, stop }
        /// The buttons and the glass around them.
        static var width: CGFloat { 68 }

        var body: some View {
            VStack(spacing: 4) {
                if controller.steering || (controller.teaching && !controller.awaitingSave) {
                    button(.locateFixed, localized("Recenter"), "center", perform: controller.center)
                }
                if controller.steering {
                    button(.route, localized("Save path"), "start", .primary, perform: controller.recordSteering)
                } else if controller.teaching {
                    button(.check, localized("Save"), "save", .primary, perform: controller.save)
                        .accessibilityLabel(controller.saveTitle)
                }
                if controller.showsCancel {
                    button(.x, localized("Cancel"), "stop", perform: controller.cancel)
                } else {
                    button(.square, localized("Stop"), "stop", .stop, perform: controller.cancel)
                }
            }
            // The names stay one size under their icons. The sentence beside them grows.
            .dynamicTypeSize(.large)
            .padding(5)
            .monitorGlass(in: RoundedRectangle(cornerRadius: 16), density: .expanded)
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) { status }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            // What to do is worth a moment. After that only news is.
            .task(id: controller.steering) {
                showsHint = true
                guard controller.steering, (try? await Task.sleep(for: .seconds(4))) != nil else { return }
                withAnimation(.easeOut(duration: 0.3)) { showsHint = false }
            }
        }

        @ViewBuilder private var status: some View {
            if !controller.status.isEmpty, showsHint || !controller.steady {
                Text(controller.status)
                    .font(MonitorTheme.font(12, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .monitorGlass(in: RoundedRectangle(cornerRadius: 10), density: .expanded)
                    .accessibilityIdentifier("motion.teach.status")
                    .frame(width: 240, alignment: statusTrailing ? .leading : .trailing)
                    // Beside the column and outside its size, so news never moves the buttons.
                    .offset(x: statusTrailing ? Self.width + 8 : -(240 + 8))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }

        private func button(
            _ icon: MonitorIcon, _ title: String, _ id: String, _ kind: Kind = .plain,
            perform: @escaping () -> Void
        ) -> some View {
            Button {
                if canInteract(), scenePhase == .active { perform() }
            } label: {
                VStack(spacing: 4) {
                    icon.view(filled: icon == .square).frame(width: 20, height: 20)
                    Text(title)
                        .font(MonitorTheme.font(10, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                .foregroundStyle(kind == .primary ? Palette.background : Palette.text)
                .padding(.horizontal, 3)
                .frame(width: 58, height: 52)
                .background(fill(kind), in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
            }
            .buttonStyle(.monitorTapTarget)
            .accessibilityIdentifier("motion.teach.\(id)")
        }

        private func fill(_ kind: Kind) -> Color {
            switch kind {
            case .plain: Palette.glassBright
            case .primary: Palette.accent
            case .stop: Palette.rec
            }
        }
    }

    /// Ends the run with the panel, whether the card or the steering buttons show.
    struct MotionPhoneLifecycle: View {
        let controller: TeachRepeatController
        let cameraID: UUID?
        @Environment(\.scenePhase) private var scenePhase

        var body: some View {
            Color.clear.frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .onChange(of: cameraID, initial: true) { _, id in controller.selectCamera(id) }
                .onChange(of: scenePhase) { _, phase in if phase != .active { controller.cancel() } }
                .onDisappear { controller.closeCard() }
        }
    }
#endif
