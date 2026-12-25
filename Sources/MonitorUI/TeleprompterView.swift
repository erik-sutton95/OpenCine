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
        private let onSettings: (() -> Void)?
        @Binding private var playing: Bool
        @Binding private var position: Double
        @Environment(\.scenePhase) private var scenePhase
        @State private var localReset = 0

        /// Native scrolling updates only these bindings. `onSettings` opens the host's settings after pausing.
        public init(
            text: String, fontSize: Double, speed: Double, mirrored: Bool,
            backgroundOpacity: Double, playing: Binding<Bool>, position: Binding<Double>,
            resetID: Int, interactive: Bool = true, onSettings: (() -> Void)? = nil
        ) {
            self.text = text
            self.fontSize = fontSize
            self.speed = speed
            self.mirrored = mirrored
            self.backgroundOpacity = backgroundOpacity
            self.resetID = resetID
            self.interactive = interactive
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
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    MonitorChromeButton(
                        playing ? MonitorLocalization.text(MonitorTeleprompterCopy.pause) : MonitorLocalization.text(MonitorTeleprompterCopy.play), size: CGSize(width: 44, height: 44),
                        action: { playing.toggle() },
                        label: {
                            (playing ? MonitorIcon.pause : MonitorIcon.play).frame(
                                width: 18, height: 18)
                        }
                    )
                    .accessibilityIdentifier("teleprompter.play")
                    MonitorChromeButton(
                        MonitorLocalization.text(MonitorTeleprompterCopy.reset), size: CGSize(width: 44, height: 44),
                        action: {
                            playing = false
                            position = 0
                            localReset += 1
                        }, label: { MonitorIcon.rotateCw.frame(width: 18, height: 18) }
                    )
                    .accessibilityIdentifier("teleprompter.reset")
                    if let onSettings {
                        MonitorChromeButton(
                            MonitorLocalization.text(MonitorTeleprompterCopy.settings), size: CGSize(width: 44, height: 44),
                            action: {
                                playing = false
                                onSettings()
                            },
                            label: { MonitorIcon.settings.frame(width: 18, height: 18) }
                        )
                        .accessibilityIdentifier("teleprompter.settings")
                    }
                }
                .padding(.horizontal, 12).frame(minHeight: 44)
                .padding(.bottom, 6)
                .disabled(!interactive)
            }
            .background(Color.black.opacity(backgroundOpacity))
            .foregroundStyle(MonitorTheme.text).tint(MonitorTheme.accent)
            .clipShape(RoundedRectangle(cornerRadius: MonitorTheme.radius))
            .allowsHitTesting(interactive)
            .onChange(of: scenePhase) { _, value in if value != .active { playing = false } }
            .onDisappear { playing = false }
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
            let insets = UIEdgeInsets(top: 16, left: 16, bottom: 16 + bounds.height * 0.6, right: 16)
            if textContainerInset != insets { textContainerInset = insets }
            super.layoutSubviews()
            guard bounds.height > 0, bounds.width > 0, script != nil, let restoredPosition else { return }
            self.restoredPosition = nil
            let end = max(0, contentSize.height - bounds.height)
            setContentOffset(CGPoint(x: 0, y: min(end, max(0, restoredPosition))), animated: false)
        }
    }
#endif
