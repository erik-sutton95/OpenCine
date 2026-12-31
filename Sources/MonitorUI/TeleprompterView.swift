#if os(iOS)
    import MonitorPresentation
    import SwiftUI
    import UIKit

    /// A bounded reader over an existing picture. Its backing plate never dims the text.
    public struct TeleprompterReader: View {
        private let text: String
        private let fontSize: Double
        private let speed: Double
        private let mirrored: Bool
        private let backgroundOpacity: Double
        private let resetID: Int
        private let interactive: Bool
        private let onSpeed: ((Double) -> Void)?
        private let onSettings: (() -> Void)?
        @Binding private var playing: Bool
        @Binding private var position: Double
        @Environment(\.scenePhase) private var scenePhase
        @State private var localReset = 0

        /// Native scrolling updates only these bindings. `onSpeed` adds the speed steps beside Play and
        /// never pauses. `onSettings` opens the host's settings after pausing.
        public init(
            text: String, fontSize: Double, speed: Double, mirrored: Bool,
            backgroundOpacity: Double, playing: Binding<Bool>, position: Binding<Double>,
            resetID: Int, interactive: Bool = true, onSpeed: ((Double) -> Void)? = nil,
            onSettings: (() -> Void)? = nil
        ) {
            self.text = text
            self.fontSize = fontSize
            self.speed = speed
            self.mirrored = mirrored
            self.backgroundOpacity = backgroundOpacity
            self.resetID = resetID
            self.interactive = interactive
            self.onSpeed = onSpeed
            self.onSettings = onSettings
            _playing = playing
            _position = position
        }

        public var body: some View {
            VStack(spacing: 0) {
                TeleprompterScroll(
                    text: text, fontSize: fontSize, speed: speed, mirrored: mirrored,
                    playing: $playing, position: $position, resetID: resetID + localReset
                )
                .accessibilityIdentifier("teleprompter.script")
                .disabled(!interactive)
                // The resting first line sits below the top band, so only moving lines fade.
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    controlBar(showsSpeed: onSpeed != nil)
                    controlBar(showsSpeed: false)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                .padding(.horizontal, 10).padding(.bottom, 10)
                .disabled(!interactive).opacity(interactive ? 1 : 0.4)
            }
            .background(Color.black.opacity(backgroundOpacity))
            .foregroundStyle(MonitorTheme.text).tint(MonitorTheme.accent)
            .clipShape(RoundedRectangle(cornerRadius: MonitorTheme.radius))
            .overlay {
                if backgroundOpacity > 0 {
                    RoundedRectangle(cornerRadius: MonitorTheme.radius).strokeBorder(MonitorTheme.border)
                        .allowsHitTesting(false)
                }
            }
            .allowsHitTesting(interactive)
            .onChange(of: scenePhase) { _, value in if value != .active { playing = false } }
            .onDisappear { playing = false }
        }

        /// One control: speed, then Play, Reset and Settings under the right thumb.
        private func controlBar(showsSpeed: Bool) -> some View {
            HStack(spacing: 0) {
                if showsSpeed {
                    speedStep(-1, sign: "\u{2212}", label: MonitorLocalization.text(MonitorTeleprompterCopy.slower), id: "teleprompter.slower")
                    VStack(spacing: 1) {
                        Text(String(Int(speed))).font(MonitorTheme.font(13, weight: .semibold)).monospacedDigit()
                        Text(MonitorLocalization.text(MonitorTeleprompterCopy.speedShort).uppercased()).font(MonitorTheme.font(7.5, weight: .semibold))
                            .kerning(0.6).foregroundStyle(MonitorTheme.muted)
                    }
                    .frame(width: 40)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(MonitorLocalization.text(MonitorTeleprompterCopy.speed)).accessibilityValue(String(Int(speed)))
                    .accessibilityIdentifier("teleprompter.speed.value")
                    speedStep(1, sign: "+", label: MonitorLocalization.text(MonitorTeleprompterCopy.faster), id: "teleprompter.faster")
                    Rectangle().fill(MonitorTheme.border).frame(width: 1, height: 24).padding(.horizontal, 4)
                }
                control(
                    playing ? MonitorLocalization.text(MonitorTeleprompterCopy.pause) : MonitorLocalization.text(MonitorTeleprompterCopy.play),
                    id: "teleprompter.play", width: 56, accented: true, action: { playing.toggle() }
                ) { (playing ? MonitorIcon.pause : MonitorIcon.play).frame(width: 18, height: 18) }
                control(
                    MonitorLocalization.text(MonitorTeleprompterCopy.reset), id: "teleprompter.reset",
                    action: {
                        playing = false
                        position = 0
                        localReset += 1
                    }
                ) { MonitorIcon.rotateCw.frame(width: 17, height: 17) }
                if let onSettings {
                    control(
                        MonitorLocalization.text(MonitorTeleprompterCopy.settings), id: "teleprompter.settings",
                        action: {
                            playing = false
                            onSettings()
                        }
                    ) { MonitorIcon.settings.frame(width: 17, height: 17) }
                }
            }
            .padding(.horizontal, 4)
            .monitorGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }

        private func speedStep(_ direction: Int, sign: String, label: String, id: String) -> some View {
            let next = TeleprompterPlayback.steppedSpeed(speed, by: direction)
            return control(label, id: id, action: { onSpeed?(next) }) {
                Text(sign).font(MonitorTheme.font(20, weight: .medium))
            }
            .disabled(next == speed).opacity(next == speed ? 0.4 : 1)
        }

        private func control<Icon: View>(
            _ title: String, id: String, width: CGFloat = 44, accented: Bool = false,
            action: @escaping () -> Void, @ViewBuilder icon: () -> Icon
        ) -> some View {
            let icon = icon()
            return Button(action: action) {
                icon.foregroundStyle(accented ? MonitorTheme.accent : MonitorTheme.text.opacity(0.86))
                    .frame(width: width, height: accented ? 36 : 44)
                    .background(
                        accented ? MonitorTheme.accent.opacity(0.16) : .clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .frame(height: 44).contentShape(Rectangle())
            }
            .buttonStyle(MonitorButtonStyle())
            .accessibilityLabel(title).accessibilityIdentifier(id)
        }
    }

    private struct TeleprompterScroll: UIViewRepresentable {
        let text: String
        let fontSize: Double
        let speed: Double
        let mirrored: Bool
        @Binding var playing: Bool
        @Binding var position: Double
        let resetID: Int

        func makeCoordinator() -> Coordinator {
            Coordinator(playing: $playing, position: $position, resetID: resetID)
        }
        func makeUIView(context: Context) -> ScriptTextView {
            let view = ScriptTextView(usingTextLayoutManager: true)
            view.configureReader()
            view.delegate = context.coordinator
            context.coordinator.view = view
            view.restoredPosition = position
            return view
        }
        func updateUIView(_ view: ScriptTextView, context: Context) {
            // Disabling scrolling makes UITextView size itself to the entire script.
            view.panGestureRecognizer.isEnabled = context.environment.isEnabled
            view.updateScript(text, fontSize: fontSize)
            view.transform = CGAffineTransform(scaleX: mirrored ? -1 : 1, y: 1)
            let coordinator = context.coordinator
            coordinator.playing = $playing
            coordinator.position = $position
            coordinator.speed = speed
            if coordinator.resetID != resetID
                || (!playing && position == 0 && view.contentOffset.y != 0)
            {
                coordinator.resetID = resetID
                coordinator.playback.reset()
                view.setContentOffset(.zero, animated: false)
            }
            coordinator.setPlaying(playing)
        }
        static func dismantleUIView(_ view: ScriptTextView, coordinator: Coordinator) {
            // The scroll delegate publishes position before the SwiftUI graph is torn down.
            coordinator.setPlaying(false)
            view.delegate = nil
        }

        @MainActor final class Coordinator: NSObject, UITextViewDelegate {
            var playing: Binding<Bool>
            var position: Binding<Double>
            weak var view: ScriptTextView?
            var speed = 36.0
            var resetID = 0
            var playback = TeleprompterPlayback()
            private var displayLink: CADisplayLink?
            private var previousTime: TimeInterval?
            init(playing: Binding<Bool>, position: Binding<Double>, resetID: Int) {
                self.playing = playing
                self.position = position
                self.resetID = resetID
            }
            func setPlaying(_ enabled: Bool) {
                if enabled, displayLink == nil {
                    playback.seek(to: Double(view?.contentOffset.y ?? 0))
                    playback.play()
                    let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
                    link.preferredFrameRateRange = CAFrameRateRange(
                        minimum: 30, maximum: 30, preferred: 30)
                    link.add(to: .main, forMode: .common)
                    displayLink = link
                } else if !enabled {
                    displayLink?.invalidate()
                    displayLink = nil
                    previousTime = nil
                    playback.pause()
                }
            }
            @objc private func tick(_ link: CADisplayLink) {
                guard let view else {
                    setPlaying(false)
                    return
                }
                let elapsed = previousTime.map { link.timestamp - $0 } ?? 0
                previousTime = link.timestamp
                playback.advance(
                    elapsed: elapsed, speed: speed,
                    end: view.contentSize.height - view.bounds.height)
                view.setContentOffset(CGPoint(x: 0, y: playback.position), animated: false)
                position.wrappedValue = playback.position
                if !playback.isPlaying {
                    setPlaying(false)
                    playing.wrappedValue = false
                }
            }
            func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
                setPlaying(false)
                playing.wrappedValue = false
            }
            func scrollViewDidScroll(_ scrollView: UIScrollView) {
                position.wrappedValue = max(0, Double(scrollView.contentOffset.y))
            }
        }
    }

    /// TextKit lays out and draws the visible text in a viewport-sized scroll view.
    private final class ScriptTextView: UITextView {
        private var script: String?
        private var needsScriptLayout = false
        private var scriptFontSize: CGFloat = 0

        func updateScript(_ script: String, fontSize: CGFloat) {
            guard self.script != script || scriptFontSize != fontSize else { return }
            self.script = script
            needsScriptLayout = true
            scriptFontSize = fontSize
            setNeedsLayout()
        }
        var restoredPosition: Double?

        func configureReader() {
            MonitorTheme.prepareResources()
            backgroundColor = .clear
            textColor = UIColor(MonitorTheme.text)
            isEditable = false
            isSelectable = false
            contentInsetAdjustmentBehavior = .never
            indicatorStyle = .white
            textContainer.lineFragmentPadding = 0
        }

        override func layoutSubviews() {
            // TextKit estimates a zero-sized view from one line until the next text change.
            // Apply the script after SwiftUI has sized the viewport so playback can reach its end.
            if bounds.width > 0, bounds.height > 0, needsScriptLayout, let script {
                needsScriptLayout = false
                if text != script { text = script }
                if font?.pointSize != scriptFontSize {
                    font = UIFont(name: "\(MonitorTheme.fontFamily)-Medium", size: scriptFontSize)
                        ?? .systemFont(ofSize: scriptFontSize, weight: .medium)
                }
            }
            let insets = UIEdgeInsets(top: 16, left: 20, bottom: 16 + bounds.height * 0.6, right: 20)
            if textContainerInset != insets { textContainerInset = insets }
            super.layoutSubviews()
            guard bounds.height > 0, bounds.width > 0, script != nil, let restoredPosition else { return }
            self.restoredPosition = nil
            let end = max(0, contentSize.height - bounds.height)
            setContentOffset(CGPoint(x: 0, y: min(end, max(0, restoredPosition))), animated: false)
        }
    }
#endif
