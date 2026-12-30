#if os(iOS)
    import MonitorUI
    import SwiftUI

    /// The motion panel's one status line. Every notice lights up once, with a light tap, so the same
    /// sentence after another tap still reads as an answer.
    struct MotionStatusLine<Palette: LiveChromePalette>: View {
        let controller: TeachRepeatController
        let blocked: String?
        let hapticsEnabled: Bool

        private var busy: Bool { controller.active || controller.switching }
        private var warns: Bool { !busy && (blocked != nil || controller.refusal != nil) }
        private var text: String {
            if !busy, let blocked { return blocked }
            return controller.status.isEmpty
                ? localized("Hold the phone still, then tap Steer.") : controller.status
        }

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if warns {
                    MonitorIcon.triangleAlert
                        .frame(width: 14, height: 14)
                        .foregroundStyle(Palette.amber)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                        .accessibilityHidden(true)
                }
                Text(text)
                    .font(MonitorTheme.font(12, weight: .semibold))
                    .foregroundStyle(busy ? Palette.accent : controller.status.isEmpty && !warns ? Palette.muted : Palette.text)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("motion.teach.status")
            }
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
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
