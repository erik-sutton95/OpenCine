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
                    // A sheet already starts below the island, so only the part it covers counts.
                    top: max(proxy.safeAreaInsets.top,
                        windowGeometry.safeArea.top - max(0, proxy.frame(in: .global).minY)),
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
                            .font(MonitorTheme.font(20)).scrollContentBackground(.hidden)
                            .accessibilityLabel(Copy.script)
                            .accessibilityIdentifier("teleprompter.script.editor")
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .monitorCardSurface()
                        if let error = model.error { failure(error) }
                    } else {
                        managerControls(wide: proxy.size.width - safe.leading - safe.trailing >= 640)
                    }
                }
                .padding(.leading, safe.leading + 14).padding(.trailing, safe.trailing + 14)
                .padding(.top, max(safe.top + 8, proxy.frame(in: .global).minY > 1 ? 18 : 0))
                .padding(.bottom, safe.bottom + 8)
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
            .alert(Copy.leaveCamera, isPresented: Binding(get: { consentURL != nil }, set: {
                if !$0 { consentURL = nil }
            }), presenting: consentURL) { url in
                Button(Copy.continueLoad) { model.loadRemote(url) }
                Button(Copy.cancel, role: .cancel) {}
            } message: { _ in Text(Copy.leaveHelp) }
        }

        private func requestLink(_ url: URL) {
            if model.requiresInternetConsent() { consentURL = url }
            else { model.loadRemote(url) }
        }

        /// The Settings page's own shape: back at the leading edge, title and subtitle, then actions.
        private var header: some View {
            HStack(spacing: 12) {
                MonitorChromeButton(editing ? Copy.cancel : Copy.close, size: CGSize(width: 44, height: 44),
                    action: {
                        model.cancelImport()
                        if editing {
                            editing = false
                        } else {
                            model.pause()
                            onClose()
                        }
                    }, label: { MonitorIcon.chevronLeft.frame(width: 18, height: 18) })
                    .accessibilityIdentifier(editing ? "teleprompter.edit.cancel" : "teleprompter.close")
                VStack(alignment: .leading, spacing: 3) {
                    Text(editing ? Copy.editScript : Copy.title)
                        .font(MonitorTheme.font(17, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.75)
                    if !editing {
                        Text(Copy.subtitle).font(MonitorTheme.font(10.5))
                            .foregroundStyle(MonitorTheme.muted).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if editing {
                    primaryPill(Copy.done) { if model.updateText(draftText) { editing = false } }
                } else if model.script != nil, model.candidate == nil {
                    primaryPill(Copy.read, icon: .play) {
                        model.pause()
                        reading = true
                    }.accessibilityIdentifier("teleprompter.read")
                }
            }.frame(minHeight: 44)
        }

        private func primaryPill(_ title: String, icon: MonitorIcon? = nil, action: @escaping () -> Void) -> some View {
            MonitorSettingsActionPill(title: title, icon: icon, tint: MonitorTheme.onAccent,
                background: MonitorTheme.accent, action: action)
        }

        private func quietPill(_ title: String, action: @escaping () -> Void) -> some View {
            MonitorSettingsActionPill(title: title, tint: MonitorTheme.secondary,
                background: MonitorTheme.surface, action: action)
        }

        private func failure(_ text: String) -> some View {
            Text(text).font(MonitorTheme.font(12.5)).foregroundStyle(MonitorTheme.recording)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("teleprompter.import.error")
        }

        private func reader(_ script: TeleprompterScript) -> some View {
            TeleprompterReader(
                text: script.text, fontSize: model.fontSize, speed: model.speed,
                mirrored: model.mirrored, backgroundOpacity: 1, playing: $model.playing,
                position: Binding(get: { model.position }, set: { model.position = $0 }),
                resetID: model.resetID, onSpeed: { model.speed = $0 },
                onSettings: {
                    model.pause()
                    reading = false
                })
        }

        private func managerControls(wide: Bool) -> some View {
            let columns = wide
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                : AnyLayout(VStackLayout(spacing: 10))
            return ScrollView {
                columns {
                    VStack(spacing: 10) {
                        if let script = model.script { savedScript(script) }
                        importCard
                    }
                    MonitorTeleprompterOptions(model: model)
                }.padding(.bottom, 12)
            }
            .monitorScrollFade()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("teleprompter.manager.controls")
        }

        private func savedScript(_ script: TeleprompterScript) -> some View {
            MonitorSettingsRowCard(title: script.sourceURL?.host ?? script.name) {
                Text(script.text.prefix(400).split(whereSeparator: \.isNewline).joined(separator: "\n"))
                    .font(MonitorTheme.font(13)).lineSpacing(3).foregroundStyle(MonitorTheme.secondary)
                    .lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Text(Copy.saved).font(MonitorTheme.font(10.5)).foregroundStyle(MonitorTheme.muted)
                    Spacer(minLength: 0)
                    if let url = script.sourceURL {
                        MonitorSettingsActionPill(title: Copy.refresh) { requestLink(url) }
                            .accessibilityIdentifier("teleprompter.import.refresh")
                    }
                    MonitorSettingsActionPill(title: Copy.edit, icon: .pencil) {
                        model.cancelImport()
                        model.pause()
                        draftText = model.script?.text ?? ""
                        editing = true
                    }
                    .accessibilityIdentifier("teleprompter.edit")
                }
                .frame(minHeight: 50)
            }
        }

        private var importCard: some View {
            MonitorSettingsRowCard(title: model.script == nil ? Copy.add : Copy.replace) {
                VStack(spacing: 0) {
                    MonitorSettingsInlineRow(title: Copy.clipboardRow, showTopDivider: false) {
                        // The system button reads the clipboard without a permission alert.
                        PasteButton(payloadType: String.self) { values in
                            if let text = values.first { model.previewPaste(text) }
                        }
                        .buttonBorderShape(.capsule).controlSize(.small).labelStyle(.titleOnly)
                        .tint(MonitorTheme.accent)
                        .accessibilityLabel(Copy.paste)
                        .accessibilityIdentifier("teleprompter.import.paste")
                    }
                    MonitorSettingsInlineRow(title: Copy.fileRow, help: Copy.fileHelp) {
                        MonitorSettingsActionPill(title: Copy.choose) {
                            model.pause()
                            files = true
                        }
                        .accessibilityLabel(Copy.file)
                        .accessibilityIdentifier("teleprompter.import.file")
                    }
                    MonitorSettingsInlineRow(title: Copy.linkRow, help: Copy.linkHelp) {
                        MonitorSettingsActionPill(title: Copy.enterLink) {
                            model.pause()
                            linkError = nil
                            linkEntry = true
                        }
                        .accessibilityLabel(Copy.link)
                        .accessibilityIdentifier("teleprompter.import.link")
                    }
                    if model.loading {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(Copy.loading).font(MonitorTheme.font(12.5)).foregroundStyle(MonitorTheme.secondary)
                            Spacer(minLength: 0)
                            quietPill(Copy.cancel, action: model.cancelImport)
                        }.frame(minHeight: 50)
                    }
                    if let error = model.error { failure(error).padding(.vertical, 10) }
                }
            }
        }

        private func importPreview(_ candidate: TeleprompterScript) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                MonitorSettingsRowCard(title: candidate.sourceURL?.host ?? candidate.name) {
                    ScrollView {
                        Text(String(candidate.text.prefix(4000))).font(MonitorTheme.font(16)).lineSpacing(4)
                            .foregroundStyle(MonitorTheme.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 12)
                    }
                    .monitorScrollFade()
                    .accessibilityIdentifier("teleprompter.import.preview")
                }
                if let error = model.error { failure(error) }
                HStack(spacing: 10) {
                    Text(candidate.text.count > 4000 ? Copy.previewLimit : model.script == nil ? "" : Copy.replaceHelp)
                        .font(MonitorTheme.font(11)).foregroundStyle(MonitorTheme.muted)
                    Spacer(minLength: 0)
                    quietPill(Copy.cancel, action: model.cancelImport)
                    primaryPill(Copy.use) { if model.useCandidate() { onUseScript?() } }
                        .accessibilityIdentifier("teleprompter.import.use")
                }.frame(minHeight: 44)
            }
        }

        private var linkForm: some View {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(Copy.link).font(MonitorTheme.font(17, weight: .semibold))
                    Spacer()
                    quietPill(Copy.cancel) { linkEntry = false }
                }
                MonitorSettingsRowCard {
                    Text(linkError ?? Copy.linkHelp)
                        .font(MonitorTheme.font(14))
                        .foregroundStyle(linkError == nil ? MonitorTheme.secondary : MonitorTheme.recording)
                        .padding(.top, 12)
                    TextField(Copy.placeholder, text: $link)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(MonitorTheme.font(16)).textFieldStyle(.plain)
                        .padding(10).background(MonitorTheme.surface, in: RoundedRectangle(cornerRadius: MonitorTheme.radius))
                        .accessibilityIdentifier("teleprompter.import.url")
                    primaryPill(Copy.preview) {
                        do {
                            linkAfterDismiss = try TeleprompterScriptImport.link(link)
                            linkEntry = false
                        } catch { linkError = Copy.invalidLink }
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
            VStack(spacing: 10) {
                MonitorSettingsRowCard(title: Copy.textSection) {
                    VStack(spacing: 0) {
                        MonitorSettingsInlineRow(title: Copy.textSize, showTopDivider: false) {
                            MonitorSettingsValueSlider(value: Binding(get: { Int(model.fontSize) },
                                set: { model.pause(); model.fontSize = Double($0) }), range: 24...72,
                                label: String(Int(model.fontSize)))
                                .accessibilityLabel(Copy.textSize).accessibilityIdentifier("teleprompter.fontSize")
                        }
                        MonitorSettingsInlineRow(title: Copy.speedShort) {
                            MonitorSettingsValueSlider(value: Binding(get: { Int(model.speed) },
                                set: { model.speed = Double($0) }), range: 10...300, label: String(Int(model.speed)))
                                .accessibilityLabel(Copy.speed).accessibilityIdentifier("teleprompter.speed")
                        }
                        MonitorSettingsSwitchInlineRow(title: Copy.mirror, isOn: model.mirrored,
                            identifier: "teleprompter.mirror") { model.mirrored.toggle() }
                    }
                }
                MonitorSettingsRowCard(title: Copy.backgroundSection) {
                    VStack(spacing: 0) {
                        MonitorSettingsSwitchInlineRow(title: Copy.livePreview, showTopDivider: false, isOn: model.showsPreview,
                            identifier: "teleprompter.preview") { model.showsPreview.toggle() }
                        MonitorSettingsInlineRow(title: Copy.opacityShort) {
                            MonitorSettingsPercentSlider(value: Binding(get: { Int((model.backgroundOpacity * 100).rounded()) },
                                set: { model.backgroundOpacity = Double($0) / 100 }), range: 0...100,
                                accessibilityLabel: Copy.opacity)
                                .accessibilityIdentifier("teleprompter.opacity")
                        }
                    }
                }
            }
        }
    }
#endif
