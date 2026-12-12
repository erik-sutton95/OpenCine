#if os(iOS)
    import MonitorPresentation
    import MonitorUI
    import OpenCineAppKitApple
    import OpenCineMedia
    import SwiftUI

    func referenceAspect(_ source: Double, effects: MonitorFrameEffects) -> Double {
        let factor = DesqueezeAssist.snap(effects.desqueezeFactor)
        return effects.desqueezeHorizontal ? source * factor : source / factor
    }

    /// The live Reference inspector: the saved image, its capture action and the comparison
    /// settings. Reference is an optional, host-owned comparison rather than a signal assist, so
    /// it joins the assist tray as its own chip (`REF`) and stays out of `MonitorAssistTool`
    /// (see `docs/ui/README.md`, Reference). Compose twin: `rememberMonitorOperatorReference`.
    public struct MonitorReferenceControls: View {
        @Bindable var store: MonitorReferenceStore
        private let canCapture: Bool
        private let displayAspect: Double?
        private let capture: @MainActor () async -> MonitorReferenceStill?
        static let toolID = MonitorReferenceCopy.chipLabel

        public init(
            store: MonitorReferenceStore, canCapture: Bool, displayAspect: Double?,
            capture: @escaping @MainActor () async -> MonitorReferenceStill?
        ) {
            self.store = store
            self.canCapture = canCapture
            self.displayAspect = displayAspect
            self.capture = capture
        }

        /// An unknown live aspect is not compatible.
        private var compatible: Bool {
            guard let displayAspect, let saved = store.saved else { return false }
            return MonitorReferenceLayout.matches(saved: saved.displayAspect, live: displayAspect)
        }

        var isActive: Bool { store.visible && compatible && canCapture }
        var allowsDividerInteraction: Bool { isActive && store.mode == .split }

        /// A tray tap (`MonitorReferenceTapAction`): with nothing saved it captures the live frame and
        /// shows it, a ready reference shows or hides, and a mismatched reference, or one that cannot
        /// be captured or compared yet, opens the options. A failed capture opens them too, where the
        /// shared flow says the reference is unavailable.
        func tap(openOptions: @escaping @MainActor () -> Void) {
            switch MonitorReferenceTapAction.resolve(
                hasReference: store.saved != nil, compatible: compatible, canCapture: canCapture,
                saving: store.saving)
            {
            case .toggle: store.visible.toggle()
            case .options: openOptions()
            case .capture:
                let store = store
                let capture = capture
                Task { @MainActor in
                    await store.save(arming: true, capture)
                    if store.failed { openOptions() }
                }
            }
        }

        /// One card, as the other inspectors use (Compose twin: one `MonitorOptionGroup`): the saved
        /// image at most 100 pt tall at its display aspect with 6 pt corners, the save action, its
        /// status and, for a compatible reference, the comparison settings.
        public var body: some View {
            MonitorInspectorCard {
                VStack(alignment: .leading, spacing: 0) {
                    if let saved = store.saved {
                        Image(decorative: saved.image, scale: 1)
                            .resizable().aspectRatio(saved.displayAspect, contentMode: .fit)
                            .clipShape(.rect(cornerRadius: 6))
                            .frame(maxWidth: .infinity, idealHeight: 100, maxHeight: 100)
                            .accessibilityLabel(MonitorReferenceCopy.savedReference)
                    } else {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(MonitorReferenceCopy.noReference)
                                .font(MonitorTheme.font(13, weight: .semibold))
                                .foregroundStyle(MonitorTheme.text)
                            Text(MonitorReferenceCopy.noReferenceHint)
                                .font(MonitorTheme.font(12))
                                .foregroundStyle(MonitorTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    MonitorReferenceSaveFlow(store: store, playback: false, capture: capture) { request in
                        MonitorSettingsActionPill(
                            title: store.saved == nil
                                ? MonitorReferenceCopy.saveLiveFrame : MonitorReferenceCopy.replaceReference,
                            action: request
                        )
                        .disabled(!canCapture || store.saving)
                        .accessibilityIdentifier("monitor.reference.capture")
                        .accessibilityValue(
                            MonitorReferenceCopy.state(saving: store.saving, hasReference: store.saved != nil))
                    }
                    .padding(.top, 8)
                    if let status {
                        Text(status)
                            .font(MonitorTheme.font(12)).foregroundStyle(MonitorTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)
                    }
                    if store.saved != nil, compatible { options }
                }
                .padding(.vertical, 12)
                .tint(MonitorTheme.accent)
                .environment(\.monitorSegmentedAppearance, .inspector)
            }
        }

        private var status: String? {
            guard store.saved != nil else { return nil }
            if store.visible && !canCapture { return MonitorReferenceCopy.waitingForPicture }
            return compatible ? nil : MonitorReferenceCopy.framingDiffers
        }

        @ViewBuilder private var options: some View {
            MonitorSettingsSwitchInlineRow(
                title: MonitorReferenceCopy.showReference, isOn: store.visible,
                identifier: "monitor.reference.visible"
            ) {
                store.visible.toggle()
            }
            MonitorSettingsInlineRow(title: MonitorReferenceCopy.mode, stacked: true) {
                // Choosing a mode also shows the comparison, as on Android.
                MonitorSegmentedControl(
                    options: MonitorReferenceStore.Mode.allCases,
                    selection: Binding(
                        get: { store.mode },
                        set: { store.mode = $0; store.visible = true }),
                    title: Self.modeTitle
                )
                .buttonStyle(MonitorSettingsButtonStyle())
            }
            if store.mode == .split {
                MonitorSettingsInlineRow(title: MonitorReferenceCopy.side, stacked: true) {
                    MonitorSegmentedControl(
                        options: [false, true],
                        selection: $store.referenceOnRight,
                        title: { $0 ? MonitorReferenceCopy.right : MonitorReferenceCopy.left }
                    )
                    .buttonStyle(MonitorSettingsButtonStyle())
                }
            }
            if store.mode == .blink {
                // Blink swaps the whole picture, so it has an interval rather than an opacity.
                MonitorSettingsInlineRow(title: MonitorReferenceCopy.blinkInterval, stacked: true) {
                    MonitorSettingsValueSlider(
                        value: Binding(
                            get: { MonitorReferenceBlink.tenths(store.blinkInterval) },
                            set: { store.blinkInterval = MonitorReferenceBlink.seconds(tenths: $0) }),
                        range: 1...100, label: MonitorReferenceCopy.intervalValue(store.blinkInterval),
                        labelWidth: 48
                    )
                    .accessibilityLabel(MonitorReferenceCopy.blinkInterval)
                    .accessibilityIdentifier("monitor.reference.blinkInterval")
                }
            } else {
                MonitorSettingsInlineRow(title: MonitorReferenceCopy.opacity, stacked: true) {
                    let opacity = store.mode == .blend ? $store.blend : $store.splitOpacity
                    MonitorSettingsPercentSlider(
                        value: Binding(
                            get: { Int((opacity.wrappedValue * 100).rounded()) },
                            set: { opacity.wrappedValue = Double($0) / 100 }),
                        range: 0...100
                    )
                    .accessibilityLabel(MonitorReferenceCopy.opacity)
                }
            }
        }

        static func modeTitle(_ mode: MonitorReferenceStore.Mode) -> String {
            switch mode {
            case .blend: MonitorReferenceCopy.blend
            case .split: MonitorReferenceCopy.split
            case .blink: MonitorReferenceCopy.blink
            }
        }
    }

    /// One capture flow for the live inspector and the paused clip: save at once when nothing is
    /// saved, otherwise ask once before replacing; a failed capture says so. A save from Playback
    /// also shows the reference for the next visit to Live View (`arming`), as on Android.
    struct MonitorReferenceSaveFlow<Content: View>: View {
        let store: MonitorReferenceStore
        let playback: Bool
        let capture: @MainActor () async -> MonitorReferenceStill?
        @ViewBuilder let content: (_ request: @escaping () -> Void) -> Content
        @State private var confirming = false

        var body: some View {
            content(request)
                .confirmationDialog(
                    MonitorReferenceCopy.replaceTitle, isPresented: $confirming,
                    titleVisibility: .visible
                ) {
                    Button(MonitorReferenceCopy.replaceConfirm, action: save)
                    Button(MonitorReferenceCopy.cancel, role: .cancel) {}
                }
                .alert(
                    MonitorReferenceCopy.unavailableTitle,
                    isPresented: Binding(
                        get: { store.failed },
                        set: { if !$0 { store.dismissFailure() } })
                ) {
                    Button(MonitorReferenceCopy.ok, action: store.dismissFailure)
                } message: {
                    Text(
                        playback
                            ? MonitorReferenceCopy.unavailablePlayback : MonitorReferenceCopy.unavailableLive)
                }
        }

        private func request() {
            if store.saved == nil { save() } else { confirming = true }
        }

        private func save() {
            Task { await store.save(arming: playback, capture) }
        }
    }

    /// Playback's paused-frame action: an icon chip in the header, beside the rating anchor.
    /// Compose twin: the `MonitorPlaybackActionChip` in `MonitorReferencePlaybackAction`.
    struct MonitorReferencePlaybackChip: View {
        let store: MonitorReferenceStore
        let enabled: Bool
        let capture: @MainActor () async -> MonitorReferenceStill?

        var body: some View {
            MonitorReferenceSaveFlow(store: store, playback: true, capture: capture) { request in
                Button(action: request) {
                    MonitorPlaybackChip(active: store.saving, enabled: enabled && !store.saving) {
                        MonitorIcon.layers
                    }
                }
                .buttonStyle(MonitorButtonStyle())
                .disabled(!enabled || store.saving)
                .accessibilityLabel(MonitorPlaybackCopy.useAsReference)
                .accessibilityIdentifier("monitor.reference.capture")
                .accessibilityValue(
                    MonitorReferenceCopy.state(saving: store.saving, hasReference: store.saved != nil))
            }
        }
    }

    /// Where the split divider sits, in the live canvas space, for the surface's drag target.
    struct MonitorReferenceDividerGeometry: Equatable {
        var visible: CGRect
        var clockwiseTurns: Int
    }

    struct MonitorReferenceDividerGeometryKey: PreferenceKey {
        static let defaultValue: MonitorReferenceDividerGeometry? = nil

        static func reduce(
            value: inout MonitorReferenceDividerGeometry?,
            nextValue: () -> MonitorReferenceDividerGeometry?
        ) {
            value = nextValue() ?? value
        }
    }

    /// The divider's segment across the visible picture: vertical for an upright picture,
    /// horizontal for a quarter-turned one.
    private func referenceDividerLine(visible: CGRect, fraction: Double, clockwiseTurns: Int)
        -> (start: CGPoint, end: CGPoint)
    {
        let turn = ((clockwiseTurns % 4) + 4) % 4
        let left = MonitorReferenceLayout.splitRect(
            in: visible, fraction: fraction, clockwiseTurns: clockwiseTurns)
        switch turn {
        case 0: return (CGPoint(x: left.maxX, y: visible.minY), CGPoint(x: left.maxX, y: visible.maxY))
        case 2: return (CGPoint(x: left.minX, y: visible.minY), CGPoint(x: left.minX, y: visible.maxY))
        case 1: return (CGPoint(x: visible.minX, y: left.minY), CGPoint(x: visible.maxX, y: left.minY))
        default: return (CGPoint(x: visible.minX, y: left.maxY), CGPoint(x: visible.maxX, y: left.maxY))
        }
    }

    /// The divider drawing both platforms share: a 1 pt white line over a 3 pt dark line, and a
    /// 12 pt white dot at its middle. Compose twin: `MonitorReferenceOverlay`'s divider.
    private struct MonitorReferenceDividerLine: View {
        let visible: CGRect
        let fraction: Double
        let clockwiseTurns: Int

        var body: some View {
            let line = referenceDividerLine(
                visible: visible, fraction: fraction, clockwiseTurns: clockwiseTurns)
            let segment = Path { path in
                path.move(to: line.start)
                path.addLine(to: line.end)
            }
            ZStack(alignment: .topLeading) {
                segment.stroke(Color.black.opacity(0.75), lineWidth: 3)
                segment.stroke(Color.white, lineWidth: 1)
                Circle().fill(Color.white).frame(width: 12, height: 12)
                    .position(
                        x: (line.start.x + line.end.x) / 2, y: (line.start.y + line.end.y) / 2)
            }
        }
    }

    /// A display-only layer laid out in the current picture's coordinates. It takes no touches:
    /// the surface places the divider's drag target (`MonitorReferenceDividerHandle`) above the
    /// picture gestures, or above an open inspector's dismiss layer.
    public struct MonitorReferenceOverlay: View {
        @Bindable private var store: MonitorReferenceStore
        private let imageRect: CGRect
        private let viewport: CGRect?
        private let displayAspect: Double
        private let mirrorHorizontal: Bool
        private let mirrorVertical: Bool
        private let clockwiseTurns: Int
        private let interactive: Bool
        /// When the current A/B blink began: it starts on the reference.
        @State private var blinkStart = Date.now

        public init(
            store: MonitorReferenceStore, imageRect: CGRect, viewport: CGRect? = nil,
            displayAspect: Double,
            mirrorHorizontal: Bool, mirrorVertical: Bool, clockwiseTurns: Int = 0,
            interactive: Bool = true
        ) {
            self.store = store
            self.imageRect = imageRect
            self.viewport = viewport
            self.displayAspect = displayAspect
            self.mirrorHorizontal = mirrorHorizontal
            self.mirrorVertical = mirrorVertical
            self.clockwiseTurns = clockwiseTurns
            self.interactive = interactive
        }

        public var body: some View {
            if store.visible, let saved = store.saved,
                MonitorReferenceLayout.matches(saved: saved.displayAspect, live: displayAspect)
            {
                GeometryReader { reader in
                    let visible = imageRect.intersection(
                        viewport ?? CGRect(origin: .zero, size: reader.size))
                    if !visible.isNull && !visible.isEmpty {
                        let split = store.mode == .split
                        ZStack(alignment: .topLeading) {
                            blinking(raster(saved.image))
                                .mask {
                                    let mask =
                                        split
                                        ? MonitorReferenceLayout.splitRect(
                                            in: visible, fraction: store.divider,
                                            clockwiseTurns: clockwiseTurns,
                                            referenceOnRight: store.referenceOnRight)
                                        : visible
                                    Rectangle().frame(width: mask.width, height: mask.height)
                                        .position(x: mask.midX, y: mask.midY)
                                }
                            if split {
                                MonitorReferenceDividerLine(
                                    visible: visible, fraction: store.divider,
                                    clockwiseTurns: clockwiseTurns)
                            }
                        }
                        .frame(width: reader.size.width, height: reader.size.height)
                        .clipped()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .background {
                            if split && interactive {
                                let origin = reader.frame(in: .named(LiveCanvasSpace.name)).origin
                                Color.clear.preference(
                                    key: MonitorReferenceDividerGeometryKey.self,
                                    value: .init(
                                        visible: visible.offsetBy(dx: origin.x, dy: origin.y),
                                        clockwiseTurns: clockwiseTurns))
                            }
                        }
                    }
                }
            }
        }

        /// Blend and Split keep their own opacity. Blink shows the reference at full for one interval,
        /// then the live picture for one, from the moment Blink or its interval was chosen.
        @ViewBuilder private func blinking(_ raster: some View) -> some View {
            if store.mode == .blink {
                let interval = MonitorReferenceBlink.clamped(store.blinkInterval)
                TimelineView(.periodic(from: blinkStart, by: interval)) { context in
                    raster.opacity(
                        MonitorReferenceBlink.showsReference(
                            elapsed: context.date.timeIntervalSince(blinkStart) + interval / 2,
                            interval: interval) ? 1 : 0)
                }
                .onAppear { blinkStart = .now }
                .onChange(of: interval) { blinkStart = .now }
            } else {
                raster.opacity(store.mode == .blend ? store.blend : store.splitOpacity)
            }
        }

        private func raster(_ image: CGImage) -> some View {
            let swapsAxes = !clockwiseTurns.isMultiple(of: 2)
            return Image(decorative: image, scale: 1).resizable()
                .frame(
                    width: swapsAxes ? imageRect.height : imageRect.width,
                    height: swapsAxes ? imageRect.width : imageRect.height
                )
                .rotationEffect(.degrees(-90 * Double(clockwiseTurns)))
                .scaleEffect(x: mirrorHorizontal ? -1 : 1, y: mirrorVertical ? -1 : 1)
                .position(x: imageRect.midX, y: imageRect.midY)
        }
    }

    /// The split divider's drag target and its accessibility element: a 44 pt band along the
    /// divider, nothing else. Taps beside it reach whatever lies below (the picture gestures, or
    /// an open inspector's dismiss layer). Compose twin: `MonitorReferenceSplitHandle`.
    struct MonitorReferenceDividerHandle: View {
        @Bindable var store: MonitorReferenceStore
        let geometry: MonitorReferenceDividerGeometry

        var body: some View {
            GeometryReader { proxy in
                let origin = proxy.frame(in: .named(LiveCanvasSpace.name)).origin
                let visible = geometry.visible.offsetBy(dx: -origin.x, dy: -origin.y)
                let line = referenceDividerLine(
                    visible: visible, fraction: store.divider,
                    clockwiseTurns: geometry.clockwiseTurns)
                let upright = geometry.clockwiseTurns.isMultiple(of: 2)
                Color.clear
                    .frame(
                        width: upright ? 44 : visible.width, height: upright ? visible.height : 44
                    )
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 4, coordinateSpace: .named(LiveCanvasSpace.name))
                            .onChanged { value in
                                store.divider = MonitorReferenceLayout.fraction(
                                    at: value.location, in: geometry.visible,
                                    clockwiseTurns: geometry.clockwiseTurns)
                            }
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(MonitorReferenceCopy.divider)
                    .accessibilityIdentifier("monitor.reference.divider")
                    .accessibilityValue(MonitorReferenceCopy.dividerValue(store.divider))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: store.divider = min(1, store.divider + 0.05)
                        case .decrement: store.divider = max(0, store.divider - 0.05)
                        @unknown default: break
                        }
                    }
                    .position(
                        x: (line.start.x + line.end.x) / 2, y: (line.start.y + line.end.y) / 2)
            }
        }
    }
#endif
