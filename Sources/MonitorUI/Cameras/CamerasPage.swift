#if os(iOS)
    import MonitorPresentation
    import SwiftUI

    /// Brand-independent camera home. Connections and persistence are injected actions;
    /// the page never creates a camera session or owns a discovery timer.
    public struct CamerasPage: View {
        public var brandName: String
        public var paired: [CameraListItem]
        public var nearby: [CameraListItem]
        /// Caption beside NEARBY: how this brand finds unsaved cameras (Android `note`).
        public var nearbyNote: String
        public var scanning: Bool
        public var busy: Bool
        public var safeArea: EdgeInsets
        /// One line under the title naming what the phone sees (`CamerasPageStatus`); nil hides it.
        public var status: CamerasPageStatus?
        public var onConnect: (String) -> Void
        public var onPair: (String?) -> Void
        public var onCancel: () -> Void
        public var onMedia: () -> Void
        public var onSettings: () -> Void
        public var onMultiview: (() -> Void)?
        public var onWatchFeed: (() -> Void)?
        public var onRename: ((String, String) -> Void)?
        public var onForget: ((String) -> Void)?
        /// Camera id, setup id. Nil hides setup chips.
        public var onConnectSetup: ((String, String) -> Void)?
        public var onAddSetup: ((String) -> Void)?
        public var onForgetSetup: ((String, String) -> Void)?
        /// Camera id, `CameraConnectFailure.Action` id.
        public var onFailureAction: ((String, String) -> Void)?

        @State private var renameItem: CameraListItem?
        @State private var removeItem: CameraListItem?
        @State private var renameText = ""

        public init(
            brandName: String, paired: [CameraListItem], nearby: [CameraListItem],
            nearbyNote: String = localized("announcing over Bluetooth"), scanning: Bool, busy: Bool,
            safeArea: EdgeInsets = EdgeInsets(), status: CamerasPageStatus? = nil,
            onConnect: @escaping (String) -> Void, onPair: @escaping (String?) -> Void,
            onCancel: @escaping () -> Void, onMedia: @escaping () -> Void,
            onSettings: @escaping () -> Void, onMultiview: (() -> Void)? = nil,
            onWatchFeed: (() -> Void)? = nil, onRename: ((String, String) -> Void)? = nil,
            onForget: ((String) -> Void)? = nil,
            onConnectSetup: ((String, String) -> Void)? = nil,
            onAddSetup: ((String) -> Void)? = nil,
            onForgetSetup: ((String, String) -> Void)? = nil,
            onFailureAction: ((String, String) -> Void)? = nil
        ) {
            self.brandName = brandName
            self.paired = paired
            self.nearby = nearby
            self.nearbyNote = nearbyNote
            self.scanning = scanning
            self.busy = busy
            self.safeArea = safeArea
            self.status = status
            self.onConnect = onConnect
            self.onPair = onPair
            self.onCancel = onCancel
            self.onMedia = onMedia
            self.onSettings = onSettings
            self.onMultiview = onMultiview
            self.onWatchFeed = onWatchFeed
            self.onRename = onRename
            self.onForget = onForget
            self.onConnectSetup = onConnectSetup
            self.onAddSetup = onAddSetup
            self.onForgetSetup = onForgetSetup
            self.onFailureAction = onFailureAction
        }

        @Environment(\.monitorWindowGeometry) private var windowGeometry
        @Environment(\.monitorChromeStyle) private var chromeStyle
        /// A desktop window's toolbar: its Media and Settings run this page's actions.
        @Environment(\.monitorDesktopCommands) private var desktopCommands
        /// This page, as the desktop window knows it: leaving clears only its own actions.
        @State private var desktopOwner = UUID()

        private var headerButtons: [CamerasPageHeaderButton] {
            CamerasPageHeaderButton.buttons(
                chrome: chromeStyle, multiview: onMultiview != nil, watchFeed: onWatchFeed != nil)
        }

        public var body: some View {
            GeometryReader { proxy in
                let tablet = min(proxy.size.width, proxy.size.height) >= 600
                let landscape = proxy.size.width > proxy.size.height
                let sideInset = max(safeArea.leading, safeArea.trailing)
                let fullLabels = landscape || tablet
                VStack(spacing: 12) {
                    header(tablet: tablet, fullLabels: fullLabels)
                    if let status { statusLine(status) }
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 14) {
                            cameraGroup(
                                localized("PAIRED"), note: localized("tap to reconnect"), items: paired, saved: true,
                                tablet: tablet)
                            if !nearby.isEmpty {
                                cameraGroup(
                                    localized("NEARBY"), note: nearbyNote, items: nearby,
                                    saved: false, tablet: tablet)
                            }
                            if paired.isEmpty && nearby.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("No cameras saved yet", bundle: .module).font(
                                        MonitorTheme.font(15, weight: .semibold))
                                    Text("Pair a new camera to start monitoring.", bundle: .module)
                                        .font(MonitorTheme.font(12)).foregroundStyle(
                                            MonitorTheme.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                                .background(
                                    MonitorTheme.surface, in: RoundedRectangle(cornerRadius: 13))
                            }
                        }
                        .padding(.bottom, 2)
                    }
                    .monitorScrollFade()
                    let footer = landscape ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
                    footer {
                        pairButton
                    }
                }
                .padding(.top, safeArea.top + windowGeometry.topControlInset + 14)
                .padding(.leading, (landscape ? sideInset : safeArea.leading) + 18)
                .padding(.trailing, (landscape ? sideInset : safeArea.trailing) + 18)
                .padding(.bottom, safeArea.bottom + 12)
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .background(MonitorTheme.background).foregroundStyle(MonitorTheme.text)
            // The window's toolbar Media and Settings (and their keys) open what this page's
            // buttons open on a phone.
            .onAppear {
                guard let sink = desktopCommands else { return }
                sink.register(desktopOwner, onSettings, onMedia, nil, nil, nil)
                sink.applyMonitorLook(media: .film)
            }
            .onDisappear { desktopCommands?.unregister(desktopOwner) }
            .alert(
                localized("Rename camera"),
                isPresented: Binding(
                    get: { renameItem != nil }, set: { if !$0 { renameItem = nil } })
            ) {
                TextField(localized("Name"), text: $renameText)
                Button(localized("Cancel"), role: .cancel) { renameItem = nil }
                Button(localized("Save")) {
                    if let item = renameItem, !busy { onRename?(item.id, renameText) }
                    renameItem = nil
                }.disabled(busy)
            } message: {
                Text("Give this camera a name you'll recognize.", bundle: .module)
            }
            .alert(
                localized("Remove camera?"),
                isPresented: Binding(
                    get: { removeItem != nil }, set: { if !$0 { removeItem = nil } })
            ) {
                Button(localized("Cancel"), role: .cancel) { removeItem = nil }
                Button(localized("Remove"), role: .destructive) {
                    if let item = removeItem, !busy { onForget?(item.id) }
                    removeItem = nil
                }.disabled(busy)
            } message: {
                Text(
                    "This removes \(removeItem?.name ?? localized("the camera")) from this phone. You can pair it again later.", bundle: .module
                )
            }
        }

        private var pairButton: some View {
            Button {
                onPair(nil)
            } label: {
                HStack(spacing: 9) {
                    CameraPageGlyph(icon: .plus).frame(width: 14, height: 14)
                    Text("Pair a new camera", bundle: .module).font(MonitorTheme.font(13, weight: .semibold))
                }
                .frame(maxWidth: .infinity).frame(height: 46)
                .background(
                    Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 11)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11).stroke(
                        MonitorTheme.secondary.opacity(0.22), lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(busy).opacity(busy ? 0.4 : 1)
            .accessibilityIdentifier("cameras.pair")
        }

        /// What the phone sees, under the title: a dot (amber when it needs attention) and one
        /// line. A status, not a button.
        private func statusLine(_ status: CamerasPageStatus) -> some View {
            HStack(spacing: 7) {
                Circle().fill(status.attention ? MonitorTheme.digitalCrop : MonitorTheme.muted)
                    .frame(width: 6, height: 6)
                Text(status.text).font(MonitorTheme.font(11.5))
                    .foregroundStyle(status.attention ? MonitorTheme.text : MonitorTheme.muted)
                    .lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status.spoken)
            .accessibilityIdentifier("cameras.phoneStatus")
        }

        private func header(tablet: Bool, fullLabels: Bool) -> some View {
            HStack(spacing: fullLabels ? 12 : 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(brandName.uppercased()).font(MonitorTheme.font(8.5, weight: .bold))
                        .tracking(1.7).foregroundStyle(MonitorTheme.accent).lineLimit(1)
                    HStack(spacing: 10) {
                        Text("Your cameras", bundle: .module).font(
                            MonitorTheme.font(tablet ? 24 : 19, weight: .semibold)
                        )
                        .tracking(-0.2).lineLimit(1).minimumScaleFactor(0.75)
                        // A status beside the title, not a button: no plate or frame.
                        if scanning {
                            HStack(spacing: 6) {
                                Circle().fill(MonitorTheme.accent).frame(width: 6, height: 6)
                                    .monitorPulse(period: MonitorMotion.scanPulseDuration)
                                if fullLabels {
                                    Text("SCANNING", bundle: .module).font(MonitorTheme.font(9.5, weight: .bold))
                                        .tracking(1.1).fixedSize()
                                }
                            }
                            .foregroundStyle(MonitorTheme.accent)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(localized("Scanning for cameras"))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if headerButtons.contains(.multiview), let onMultiview {
                    Menu {
                        Button(localized("Open Multiview"), action: onMultiview).disabled(busy)
                        if let onWatchFeed {
                            Button(localized("Watch a feed"), action: onWatchFeed).disabled(busy)
                        }
                    } label: {
                        headerIcon(
                            .grid, title: fullLabels ? "Multi-view" : nil, tablet: tablet,
                            accented: true)
                    } primaryAction: {
                        if !busy { onMultiview() }
                    }
                    .monitorMenuStyle()
                    .disabled(busy).accessibilityLabel(localized("Open Multiview"))
                    .accessibilityHint(localized("Touch and hold for Watch a feed"))
                    .accessibilityIdentifier("cameras.multiview")
                } else if headerButtons.contains(.watchFeed), let onWatchFeed {
                    Button(action: onWatchFeed) { headerIcon(.eye, tablet: tablet) }.disabled(busy)
                        .accessibilityLabel(localized("Watch a feed")).accessibilityIdentifier(
                            "cameras.watchFeed")
                }
                if headerButtons.contains(.media) {
                    Button(action: onMedia) { headerIcon(.film, tablet: tablet) }
                        .accessibilityLabel(localized("Media library")).accessibilityIdentifier("cameras.media")
                }
                if headerButtons.contains(.settings) {
                    Button(action: onSettings) { headerIcon(.settings, tablet: tablet) }
                        .accessibilityLabel(localized("Settings")).accessibilityIdentifier("cameras.settings")
                }
            }
            .buttonStyle(.plain)
        }

        private func headerIcon(
            _ icon: CameraPageIcon, title: String? = nil, tablet: Bool, accented: Bool = false
        ) -> some View {
            // Same footprint as Live View's settings/media buttons.
            let side = MonitorSystemButtonMetrics.side(tablet: tablet)
            let glyph = MonitorSystemButtonMetrics.iconSide(tablet: tablet)
            return HStack(spacing: 8) {
                CameraPageGlyph(icon: icon)
                    .foregroundStyle(accented ? MonitorTheme.accent : MonitorTheme.secondary)
                    .frame(width: glyph, height: glyph)
                if let title {
                    Text(MonitorLocalization.text(title)).font(MonitorTheme.font(12.5, weight: .semibold)).fixedSize()
                }
            }
            .padding(.horizontal, title == nil ? 0 : 11)
            .frame(minWidth: side).frame(height: side)
            .background(
                accented ? MonitorTheme.accent.opacity(0.12) : MonitorTheme.secondary.opacity(0.1),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12).stroke(
                    accented ? MonitorTheme.accent.opacity(0.3) : .clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }

        private func cameraGroup(
            _ title: String, note: String, items: [CameraListItem], saved: Bool, tablet: Bool
        ) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(MonitorLocalization.text(title)).font(MonitorTheme.font(8.5, weight: .bold)).tracking(1.7)
                    Text(MonitorLocalization.text(note)).font(MonitorTheme.font(9)).tracking(0.9)
                }.foregroundStyle(MonitorTheme.faint)
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: 8), count: tablet ? 2 : 1),
                    spacing: 8
                ) {
                    cameraRows(items, saved: saved)
                }
            }
        }

        private func cameraRows(_ items: [CameraListItem], saved: Bool)
            -> ForEach<[CameraListItem], String, CameraCatalogCard>
        {
            let rename: (@MainActor @Sendable (CameraListItem) -> Void)?
            if onRename == nil {
                rename = nil
            } else {
                rename = { item in
                    renameText = item.name
                    renameItem = item
                }
            }
            let remove: (@MainActor @Sendable (CameraListItem) -> Void)?
            if onForget == nil {
                remove = nil
            } else {
                remove = { item in removeItem = item }
            }
            var connectSetup: (@MainActor @Sendable (CameraListItem, CameraSetupChip) -> Void)?
            if let onConnectSetup {
                connectSetup = { item, setup in if !busy { onConnectSetup(item.id, setup.id) } }
            }
            var addSetup: (@MainActor @Sendable (CameraListItem) -> Void)?
            if let onAddSetup {
                addSetup = { item in if !busy { onAddSetup(item.id) } }
            }
            var forgetSetup: (@MainActor @Sendable (CameraListItem, CameraSetupChip) -> Void)?
            if let onForgetSetup {
                forgetSetup = { item, setup in if !busy { onForgetSetup(item.id, setup.id) } }
            }
            var failureAction: (@MainActor @Sendable (CameraListItem, String) -> Void)?
            if let onFailureAction {
                failureAction = { item, action in if !busy { onFailureAction(item.id, action) } }
            }
            let actions = CameraCatalogActions(
                activate: { activate($0, saved: saved) }, cancel: { onCancel() },
                rename: rename, remove: remove, connectSetup: connectSetup, addSetup: addSetup,
                forgetSetup: forgetSetup, failureAction: failureAction)
            return CameraCatalogRows.make(items, saved: saved, busy: busy, actions: actions)
        }

        private func activate(_ item: CameraListItem, saved: Bool) {
            guard !busy else { return }
            if saved { onConnect(item.id) } else { onPair(item.id) }
        }
    }
    /// Rendering a lazy camera collection only copies immutable row values.
    /// Native session and rename/remove bindings are captured as MainActor actions.
    struct CameraCatalogActions: Sendable {
        let activate: @MainActor @Sendable (CameraListItem) -> Void
        let cancel: @MainActor @Sendable () -> Void
        let rename: (@MainActor @Sendable (CameraListItem) -> Void)?
        let remove: (@MainActor @Sendable (CameraListItem) -> Void)?
        var connectSetup: (@MainActor @Sendable (CameraListItem, CameraSetupChip) -> Void)? = nil
        var addSetup: (@MainActor @Sendable (CameraListItem) -> Void)? = nil
        var forgetSetup: (@MainActor @Sendable (CameraListItem, CameraSetupChip) -> Void)? = nil
        var failureAction: (@MainActor @Sendable (CameraListItem, String) -> Void)? = nil
    }

    enum CameraCatalogRows {
        nonisolated static func make(
            _ items: [CameraListItem], saved: Bool, busy: Bool, actions: CameraCatalogActions
        ) -> ForEach<[CameraListItem], String, CameraCatalogCard> {
            ForEach(items) { item in
                CameraCatalogCard(item: item, saved: saved, busy: busy, actions: actions)
            }
        }
    }

    struct CameraCatalogCard: View {
        nonisolated let item: CameraListItem
        nonisolated let saved: Bool
        nonisolated let busy: Bool
        nonisolated let actions: CameraCatalogActions

        nonisolated init(
            item: CameraListItem, saved: Bool, busy: Bool, actions: CameraCatalogActions
        ) {
            self.item = item
            self.saved = saved
            self.busy = busy
            self.actions = actions
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 11) {
                    CameraPageGlyph(icon: .camera)
                        .frame(width: 19, height: 19).foregroundStyle(
                            item.isPrimary ? MonitorTheme.accent : MonitorTheme.muted
                        )
                        .frame(width: 40, height: 40)
                        .background(
                            item.isPrimary
                                ? MonitorTheme.accent.opacity(0.14) : Color.white.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 10))
                    Button {
                        actions.activate(item)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name).font(MonitorTheme.font(14.5, weight: .semibold))
                                .foregroundStyle(.white).lineLimit(1)
                            Text(MonitorLocalization.text(item.subtitle)).font(MonitorTheme.font(9.5)).foregroundStyle(
                                MonitorTheme.muted
                            ).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(busy)
                    if !item.badge.isEmpty {
                        Text(MonitorLocalization.text(item.badge)).font(MonitorTheme.font(8, weight: .bold)).tracking(1.1)
                            .foregroundStyle(
                                item.isPrimary ? MonitorTheme.accent : MonitorTheme.muted
                            )
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(
                                item.isPrimary
                                    ? MonitorTheme.accent.opacity(0.16) : Color.white.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 5)
                            )
                            .lineLimit(1).fixedSize()
                    }
                    if let bars = item.signalBars { CameraSignalBars(count: bars) }
                }
                if !item.details.isEmpty {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 80), alignment: .leading)],
                        alignment: .leading, spacing: 8
                    ) {
                        MonitorSnapshotRows(item.details) { detail in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(MonitorLocalization.text(detail.title).uppercased()).font(
                                    MonitorTheme.font(8, weight: .bold)
                                ).tracking(1.2).foregroundStyle(MonitorTheme.faint)
                                Text(detail.value).font(MonitorTheme.font(10.5, weight: .semibold))
                                    .foregroundStyle(MonitorTheme.secondary)
                            }
                        }
                    }
                }
                if saved, let connect = actions.connectSetup, !item.setups.isEmpty {
                    setupChips(connect: connect)
                }
                if item.isBusy, !item.steps.isEmpty {
                    CameraConnectProgress(steps: item.steps)
                }
                if let failure = item.failure, !item.isBusy {
                    failureBanner(failure)
                }
                HStack(spacing: 7) {
                    if item.isBusy, !item.steps.isEmpty {
                        Text(CameraConnectProgress.caption(item.steps))
                            .font(MonitorTheme.font(10.5)).foregroundStyle(MonitorTheme.muted)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                            .animation(
                                .easeInOut(duration: 0.25),
                                value: CameraConnectProgress.caption(item.steps))
                    } else if item.isBusy {
                        CameraProgressLabel(title: item.status)
                    } else if item.failure == nil {
                        Text(MonitorLocalization.text(item.status)).font(MonitorTheme.font(9.5)).foregroundStyle(
                            item.isAvailable ? MonitorTheme.muted : MonitorTheme.faint
                        ).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if saved && (actions.rename != nil || actions.remove != nil) {
                        Menu {
                            if let rename = actions.rename {
                                Button(localized("Rename")) { rename(item) }
                            }
                            if let remove = actions.remove {
                                Button(localized("Remove"), role: .destructive) { remove(item) }
                            }
                        } label: {
                            CameraPageGlyph(icon: .more).frame(
                                width: 15, height: 15
                            ).frame(width: 36, height: 44)
                        }.monitorMenuStyle().disabled(busy).accessibilityLabel(localized("Options for \(item.name)"))
                    }
                    if let failure = item.failure, !item.isBusy, let act = actions.failureAction {
                        ForEach(failure.actions) { action in
                            Button(MonitorLocalization.text(action.title)) { act(item, action.id) }
                                .buttonStyle(CameraPageButtonStyle(primary: action.primary))
                                .disabled(busy)
                        }
                    } else {
                        Button {
                            if item.isBusy { actions.cancel() } else { actions.activate(item) }
                        } label: {
                            Text(item.isBusy ? localized("Cancel") : item.actionTitle)
                        }
                        .buttonStyle(CameraPageButtonStyle(primary: item.isPrimary && !item.isBusy))
                        .disabled(busy && !item.isBusy)
                        .accessibilityLabel(
                            item.isBusy
                                ? localized("Cancel connecting to \(item.name)")
                                : "\(item.actionTitle) \(item.name)")
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 13)
            // A Mac's right-click on the card offers what its "..." button offers.
            .monitorMacContextMenu {
                if saved, !busy {
                    if let rename = actions.rename { Button(localized("Rename")) { rename(item) } }
                    if let remove = actions.remove { Button(localized("Remove"), role: .destructive) { remove(item) } }
                }
            }
            .background(
                item.isPrimary
                    ? Color(red: 28 / 255, green: 30 / 255, blue: 31 / 255)
                    : Color(red: 23 / 255, green: 24 / 255, blue: 25 / 255),
                in: RoundedRectangle(cornerRadius: 13)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13).stroke(
                    item.isPrimary ? MonitorTheme.accent.opacity(0.26) : Color.white.opacity(0.06),
                    lineWidth: 1))
        }

        /// Setup tabs: one per way in, plus Add setup. Scrolls sideways
        /// rather than truncating on a portrait phone.
        private func setupChips(
            connect: @escaping @MainActor @Sendable (CameraListItem, CameraSetupChip) -> Void
        ) -> some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(item.setups) { setup in
                        // Network names and custom setup titles are not localization keys.
                        let title = setup.title == "Camera Wi-Fi" || setup.title == "Hotspot"
                            ? MonitorLocalization.text(setup.title) : setup.title
                        Button {
                            connect(item, setup)
                        } label: {
                            chipLabel(title, active: setup.isActive)
                        }
                        .buttonStyle(.plain).disabled(busy)
                        .contextMenu {
                            if setup.canForget, let forget = actions.forgetSetup {
                                Button(localized("Forget \(setup.title) setup"), role: .destructive) {
                                    forget(item, setup)
                                }
                            }
                        }
                        .accessibilityLabel(localized("Connect \(item.name) over \(setup.title)"))
                        .accessibilityIdentifier("cameras.setup.\(setup.kind ?? setup.id)")
                    }
                    if item.canAddSetup, let add = actions.addSetup {
                        Button {
                            add(item)
                        } label: {
                            HStack(spacing: 6) {
                                CameraPageGlyph(icon: .plus).frame(width: 11, height: 11)
                                Text("Add setup", bundle: .module)
                            }
                            .font(MonitorTheme.font(11, weight: .semibold))
                            .foregroundStyle(MonitorTheme.muted)
                            .padding(.horizontal, 12).frame(minHeight: 34)
                            .overlay(
                                RoundedRectangle(cornerRadius: 9).stroke(
                                    MonitorTheme.secondary.opacity(0.22),
                                    style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            )
                            .padding(.vertical, 5).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(busy)
                        .accessibilityLabel(localized("Add a setup for \(item.name)"))
                        .accessibilityIdentifier("cameras.addSetup")
                    }
                }
            }
            .monitorScrollFade(.horizontal)
        }

        private func failureBanner(_ failure: CameraConnectFailure) -> some View {
            let warning = MonitorTheme.linkHealthColor(.watch)
            return HStack(alignment: .top, spacing: 12) {
                MonitorIcon.triangleAlert.frame(width: 20, height: 20).foregroundStyle(warning)
                VStack(alignment: .leading, spacing: 5) {
                    Text(CameraConnectionCopy.text(failure.title)).font(MonitorTheme.font(13.5, weight: .semibold))
                    Text(CameraConnectionCopy.text(failure.message)).font(MonitorTheme.font(11.5))
                        .foregroundStyle(MonitorTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let link = failure.link, let act = actions.failureAction {
                        Button(CameraConnectionCopy.text(link.title)) { act(item, link.id) }
                            .font(MonitorTheme.font(12, weight: .semibold))
                            .foregroundStyle(MonitorTheme.accent)
                            .frame(minHeight: 44).contentShape(Rectangle())
                            .buttonStyle(.plain).disabled(busy)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.top, 12)
            .padding(.bottom, failure.link == nil ? 12 : 0)
            .background(warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(warning.opacity(0.3), lineWidth: 1))
            .accessibilityElement(children: .contain)
        }

        private func chipLabel(_ title: String, active: Bool) -> some View {
            Text(title).font(MonitorTheme.font(11, weight: .semibold))
                .foregroundStyle(active ? Color.white : MonitorTheme.muted)
                .padding(.horizontal, 12).frame(minHeight: 34)
                .background(
                    active ? MonitorTheme.accent.opacity(0.16) : Color.white.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 9)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9).stroke(
                        active ? MonitorTheme.accent.opacity(0.45) : Color.white.opacity(0.06),
                        lineWidth: 1)
                )
                // 34 pt chip, 44 pt tap target.
                .padding(.vertical, 5).contentShape(Rectangle())
        }
    }

    // Connection steps arrive as rendered strings from the shared connection model.
    // Match only its fixed wording. Never look up a network name as a localization key.
    private enum CameraConnectionCopy {
        static func text(_ value: String) -> String {
            if value == "Looking for the camera" { return localized("Looking for the camera") }
            let templates = [
                ("Moving the camera to ", ""),
                ("Joining ", " on this iPhone"),
                ("Finding the camera on ", ""),
                ("Couldn’t connect over ", ""),
                ("Connect over ", " instead"),
                ("The camera could not join “", "” without a password. Check the Wi-Fi password: edit the setup and enter it."),
            ]
            let literal = MonitorLocalization.text(value)
            guard literal == value else { return literal }
            for (prefix, suffix) in templates where value.hasPrefix(prefix) && value.hasSuffix(suffix) {
                guard value.count > prefix.count + suffix.count else { continue }
                let name = String(value.dropFirst(prefix.count).dropLast(suffix.count))
                return String(format: MonitorLocalization.text(prefix + "%@" + suffix), name)
            }
            return value
        }
    }

    /// Connection progress as one bar that fills per step with a sweep running through it.
    /// The card shows `caption` beside Cancel.
    struct CameraConnectProgress: View {
        let steps: [CameraConnectStep]
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var sweep = false

        static func caption(_ steps: [CameraConnectStep]) -> String {
            guard
                let step = steps.first(where: { $0.state == .active })
                    ?? steps.last(where: { $0.state == .done })
            else { return localized("Connecting") }
            let title = CameraConnectionCopy.text(step.title)
            return step.detail.isEmpty ? title : "\(title) · \(CameraConnectionCopy.text(step.detail))"
        }

        private var fraction: Double {
            let done = steps.filter { $0.state == .done }.count
            let active = steps.contains { $0.state == .active } ? 0.5 : 0
            return max(0.06, min(1, (Double(done) + active) / Double(max(steps.count, 1))))
        }

        var body: some View {
            GeometryReader { proxy in
                let fill = proxy.size.width * fraction
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule().fill(MonitorTheme.accent).frame(width: fill)
                        .overlay(alignment: .leading) {
                            if !reduceMotion {
                                LinearGradient(
                                    colors: [.clear, .white.opacity(0.55), .clear],
                                    startPoint: .leading, endPoint: .trailing
                                )
                                .frame(width: 70)
                                .offset(x: sweep ? fill : -70)
                            }
                        }
                        .clipShape(Capsule())
                        .animation(.easeInOut(duration: 0.45), value: fraction)
                }
            }
            .frame(height: 4)
            .padding(.vertical, 2)
            .onAppear {
                withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) {
                    sweep = true
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.caption(steps))
            .accessibilityValue(localized("\(String(Int(fraction * 100))) percent"))
        }
    }
#endif
