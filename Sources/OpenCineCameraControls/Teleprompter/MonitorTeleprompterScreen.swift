#if os(iOS)
    import Foundation
    import MonitorPresentation
    import MonitorUI
    import OpenCineAppKit
    import SwiftUI
    import UniformTypeIdentifiers

    private typealias Copy = MonitorTeleprompterCopy

    /// Shared script manager and offline reader. The host retains the camera session beneath it.
    public struct MonitorTeleprompterScreen: View {
        @Bindable private var model: MonitorTeleprompterModel
        private let onClose: () -> Void
        private let onUseScript: (() -> Void)?
        @State private var files = false
        @State private var linkEntry = false
        @State private var link = ""
        @State private var linkError: String?
        @State private var linkAfterDismiss: URL?
        @State private var consentURL: URL?
        @State private var editing = false
        @State private var draftText = ""
        @State private var reading = false
        @Environment(\.monitorWindowGeometry) private var windowGeometry

        /// `onUseScript` reveals a live monitor; absent it, the saved script remains available offline.
        public init(
            model: MonitorTeleprompterModel, onClose: @escaping () -> Void,
            onUseScript: (() -> Void)? = nil
        ) {
            self.model = model
            self.onClose = onClose
            self.onUseScript = onUseScript
        }

        public var body: some View {
            GeometryReader { proxy in
                let safe = MonitorSafeArea(
                    top: max(proxy.safeAreaInsets.top, windowGeometry.safeArea.top),
                    leading: max(proxy.safeAreaInsets.leading, windowGeometry.safeArea.leading),
                    bottom: windowGeometry.validSize == nil
                        ? proxy.safeAreaInsets.bottom : windowGeometry.safeArea.bottom,
                    trailing: max(proxy.safeAreaInsets.trailing, windowGeometry.safeArea.trailing))
                VStack(spacing: 12) {
                    header
                    if let candidate = model.candidate {
                        importPreview(candidate)
                    } else if editing {
                        TextEditor(text: $draftText)
                            .font(MonitorTheme.font(22)).scrollContentBackground(.hidden)
                            .accessibilityLabel(MonitorLocalization.text(Copy.script))
                            .accessibilityIdentifier("teleprompter.script.editor")
                        if let error = model.error {
                            Text(MonitorLocalization.text(error)).foregroundStyle(MonitorTheme.recording)
                        }
                    } else {
                        managerControls
                    }
                }
                .padding(.leading, safe.leading + 20).padding(.trailing, safe.trailing + 20)
                .padding(.top, safe.top + 12).padding(.bottom, safe.bottom + 12)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .background(MonitorTheme.background).foregroundStyle(MonitorTheme.text)
            }
            .font(MonitorTheme.font(14))
            .ignoresSafeArea(.container)
            .tint(MonitorTheme.accent)
            .onAppear { model.pause() }
            .onDisappear { model.pause() }
            .fullScreenCover(isPresented: $reading, onDismiss: { model.pause() }) {
                if let script = model.script {
                    GeometryReader { proxy in
                        reader(script)
                            .padding(.leading, max(proxy.safeAreaInsets.leading, windowGeometry.safeArea.leading))
                            .padding(.trailing, max(proxy.safeAreaInsets.trailing, windowGeometry.safeArea.trailing))
                            .padding(.top, max(proxy.safeAreaInsets.top, windowGeometry.safeArea.top))
                            .padding(.bottom, max(proxy.safeAreaInsets.bottom, windowGeometry.safeArea.bottom))
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .background(MonitorTheme.canvas)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("teleprompter.reader")
                    }.ignoresSafeArea(.container)
                }
            }
            .fileImporter(
                isPresented: $files,
                allowedContentTypes: [.plainText, UTType(filenameExtension: "md") ?? .plainText]
            ) { result in
                switch result {
                case .success(let url): model.load { try await MonitorTeleprompterLoader.file(url) }
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError {
                        model.load { throw error }
                    }
                }
            }
            .sheet(isPresented: $linkEntry, onDismiss: {
                if let url = linkAfterDismiss {
                    linkAfterDismiss = nil
                    requestLink(url)
                }
            }) { linkForm.presentationDetents([.medium]) }
            .alert(MonitorLocalization.text(Copy.leaveCamera), isPresented: Binding(get: { consentURL != nil }, set: {
                if !$0 { consentURL = nil }
            }), presenting: consentURL) { url in
                Button(MonitorLocalization.text(Copy.continueLoad)) { model.loadRemote(url) }
                Button(MonitorLocalization.text(Copy.cancel), role: .cancel) {}
            } message: { _ in Text(MonitorLocalization.text(Copy.leaveHelp)) }
        }

        private func requestLink(_ url: URL) {
            if model.requiresInternetConsent() { consentURL = url }
            else { model.loadRemote(url) }
        }

        private var header: some View {
            HStack(spacing: 16) {
                Text(editing ? MonitorLocalization.text(Copy.editScript) : MonitorLocalization.text(Copy.title)).font(
                    MonitorTheme.font(20, weight: .semibold)
                )
                .lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                if editing {
                    MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.cancel)) {
                        model.cancelImport()
                        editing = false
                    }
                    MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.done)) {
                        if model.updateText(draftText) { editing = false }
                    }
                } else {
                    if model.script != nil {
                        MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.read)) {
                            model.pause()
                            reading.toggle()
                            editing = false
                        }.accessibilityIdentifier("teleprompter.read")
                    }
                    MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.close)) {
                        model.pause()
                        model.cancelImport()
                        onClose()
                    }.accessibilityIdentifier("teleprompter.close")
                }
            }.frame(minHeight: 44)
        }

        private func reader(_ script: TeleprompterScript) -> some View {
            TeleprompterReader(
                text: script.text, fontSize: model.fontSize, speed: model.speed,
                mirrored: model.mirrored, backgroundOpacity: 1, playing: $model.playing,
                position: Binding(get: { model.position }, set: { model.position = $0 }),
                resetID: model.resetID,
                onSettings: {
                    model.pause()
                    reading = false
                })
        }

        private var managerControls: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    MonitorSettingsRowCard(title: MonitorLocalization.text(Copy.add)) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { importButtons }
                            VStack(alignment: .leading, spacing: 12) { importButtons }
                        }.padding(.vertical, 8)
                    }
                    if model.loading {
                        HStack {
                            ProgressView()
                            Text(MonitorLocalization.text(Copy.loading))
                            Spacer()
                            MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.cancel), action: model.cancelImport)
                        }
                    }
                    if let error = model.error {
                        Text(MonitorLocalization.text(error)).foregroundStyle(MonitorTheme.recording).accessibilityIdentifier(
                            "teleprompter.import.error")
                    }
                    if let script = model.script {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(script.sourceURL?.host ?? script.name).font(MonitorTheme.font(16, weight: .semibold))
                                Text(MonitorLocalization.text(Copy.saved)).font(
                                    MonitorTheme.font(12)
                                )
                                .foregroundStyle(MonitorTheme.secondary)
                            }
                            Spacer()
                            MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.edit)) {
                                model.cancelImport()
                                model.pause()
                                draftText = model.script?.text ?? ""
                                editing = true
                            }
                            .accessibilityIdentifier("teleprompter.edit")
                            if let url = script.sourceURL {
                                MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.refresh)) {
                                    requestLink(url)
                                }
                                .accessibilityIdentifier("teleprompter.import.refresh")
                            }
                        }
                    } else {
                        Text(MonitorLocalization.text(Copy.emptyHelp))
                        .foregroundStyle(MonitorTheme.secondary)
                    }
                    MonitorTeleprompterOptions(model: model)
                }.padding(.bottom, 12)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("teleprompter.manager.controls")
        }

        @ViewBuilder private var importButtons: some View {
            PasteButton(payloadType: String.self) { values in
                if let text = values.first { model.previewPaste(text) }
            }
            .buttonBorderShape(.capsule)
            .labelStyle(.titleOnly)
            .tint(MonitorTheme.accent)
            .accessibilityLabel(MonitorLocalization.text(Copy.paste))
            .accessibilityIdentifier("teleprompter.import.paste")
            MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.file)) {
                model.pause()
                files = true
            }
            .accessibilityIdentifier("teleprompter.import.file")
            MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.link)) {
                model.pause()
                linkError = nil
                linkEntry = true
            }
            .accessibilityIdentifier("teleprompter.import.link")
        }

        private func importPreview(_ candidate: TeleprompterScript) -> some View {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(MonitorLocalization.text(Copy.preview)): \(candidate.sourceURL?.host ?? candidate.name)").font(MonitorTheme.font(16, weight: .semibold))
                if model.script != nil {
                    Text(MonitorLocalization.text(Copy.replaceHelp)).foregroundStyle(
                        MonitorTheme.secondary)
                }
                if candidate.text.count > 4000 {
                    Text(MonitorLocalization.text(Copy.previewLimit))
                    .font(MonitorTheme.font(12)).foregroundStyle(MonitorTheme.secondary)
                }
                ScrollView {
                    Text(String(candidate.text.prefix(4000))).font(MonitorTheme.font(20)).frame(
                        maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("teleprompter.import.preview")
                if let error = model.error {
                    Text(MonitorLocalization.text(error)).foregroundStyle(MonitorTheme.recording)
                        .accessibilityIdentifier("teleprompter.import.error")
                }
                HStack(spacing: 16) {
                    MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.cancel), action: model.cancelImport)
                    Spacer()
                    MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.use)) {
                        if model.useCandidate() { onUseScript?() }
                    }

                    .accessibilityIdentifier(
                        "teleprompter.import.use")
                }.frame(minHeight: 44)
            }
        }

        private var linkForm: some View {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(MonitorLocalization.text(Copy.link)).font(MonitorTheme.font(20, weight: .semibold))
                    Spacer()
                    MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.cancel)) { linkEntry = false }
                }
                MonitorSettingsRowCard {
                    Text(linkError ?? MonitorLocalization.text(Copy.linkHelp))
                        .font(MonitorTheme.font(14))
                        .foregroundStyle(linkError == nil ? MonitorTheme.secondary : MonitorTheme.recording)
                        .padding(.top, 12)
                    TextField(Copy.placeholder, text: $link)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(MonitorTheme.font(16)).textFieldStyle(.plain)
                        .padding(10).background(MonitorTheme.surface, in: RoundedRectangle(cornerRadius: MonitorTheme.radius))
                        .accessibilityIdentifier("teleprompter.import.url")
                    MonitorSettingsActionPill(title: MonitorLocalization.text(Copy.preview)) {
                        do {
                            linkAfterDismiss = try TeleprompterScriptImport.link(link)
                            linkEntry = false
                        } catch { linkError = MonitorLocalization.text(Copy.invalidLink) }
                    }.accessibilityIdentifier("teleprompter.import.load")
                        .padding(.bottom, 8)
                }
                Spacer()
            }
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MonitorTheme.background).foregroundStyle(MonitorTheme.text)
        }
    }

    /// The inspector and standalone editor expose the same reader controls and labels.
    struct MonitorTeleprompterOptions: View {
        @Bindable var model: MonitorTeleprompterModel
        var body: some View {
            MonitorSettingsRowCard {
                MonitorSettingsInlineRow(title: MonitorLocalization.text(Copy.textSize), showTopDivider: false) {
                    MonitorSettingsValueSlider(value: Binding(get: { Int(model.fontSize) },
                        set: { model.pause(); model.fontSize = Double($0) }), range: 24...72,
                        label: String(Int(model.fontSize)))
                        .accessibilityLabel(MonitorLocalization.text(Copy.textSize)).accessibilityIdentifier("teleprompter.fontSize")
                }
                MonitorSettingsInlineRow(title: MonitorLocalization.text(Copy.speed)) {
                    MonitorSettingsValueSlider(value: Binding(get: { Int(model.speed) },
                        set: { model.speed = Double($0) }), range: 10...300, label: String(Int(model.speed)))
                        .accessibilityLabel(MonitorLocalization.text(Copy.speed)).accessibilityIdentifier("teleprompter.speed")
                }
                MonitorSettingsSwitchInlineRow(title: MonitorLocalization.text(Copy.mirror), isOn: model.mirrored,
                    identifier: "teleprompter.mirror") { model.mirrored.toggle() }
                MonitorSettingsSwitchInlineRow(title: MonitorLocalization.text(Copy.livePreview), isOn: model.showsPreview,
                    identifier: "teleprompter.preview") { model.showsPreview.toggle() }
                MonitorSettingsInlineRow(title: MonitorLocalization.text(Copy.opacity)) {
                    MonitorSettingsPercentSlider(value: Binding(get: { Int((model.backgroundOpacity * 100).rounded()) },
                        set: { model.backgroundOpacity = Double($0) / 100 }), range: 0...100,
                        accessibilityLabel: MonitorLocalization.text(Copy.opacity))
                        .accessibilityIdentifier("teleprompter.opacity")
                }
            }
        }
    }
#endif
