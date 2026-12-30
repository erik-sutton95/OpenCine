#if os(iOS)
    import MonitorUI
    import SwiftUI

    /// The motion panel's one status line. Every notice lights up once, with a light tap, so the same
    /// sentence after another tap still reads as an answer.
    struct MotionStatusLine<Palette: LiveChromePalette>: View {
        let controller: TeachRepeatController
        let hapticsEnabled: Bool

        private var busy: Bool { controller.active || controller.switching }

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if controller.refusal != nil {
                    MonitorIcon.triangleAlert
                        .frame(width: 14, height: 14)
                        .foregroundStyle(Palette.amber)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                        .accessibilityHidden(true)
                }
                Text(controller.status)
                    .foregroundStyle(busy ? Palette.accent : Palette.text)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("motion.teach.status")
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .phaseAnimator([false, true], trigger: controller.notice) { content, lit in
                content.background(
                    Palette.amber.opacity(lit && !busy ? 0.35 : 0), in: RoundedRectangle(cornerRadius: 8))
            } animation: { lit in
                lit ? .easeIn(duration: 0.08) : .easeOut(duration: 0.6)
            }
            .onChange(of: controller.notice) {
                guard !busy else { return }
                OperatorSettingsHaptics.selection(enabled: hapticsEnabled)
                AccessibilityNotification.Announcement(controller.status).post()
            }
        }
    }
#endif
