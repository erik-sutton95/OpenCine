import MonitorPresentation

// Camera controls stay above the reader. Keep its line breaks until pause or a window change.
struct TeleprompterPlate: Equatable {
    let viewport: MonitorRect
    let safeArea: MonitorSafeArea
    let frame: MonitorRect

    init(previous: Self?, playing: Bool, viewport: MonitorRect, safeArea: MonitorSafeArea, fit: () -> MonitorRect) {
        if playing, let previous, previous.viewport == viewport, previous.safeArea == safeArea,
            previous.frame.width > 0, previous.frame.height > 0
        {
            self = previous
            return
        }
        self.viewport = viewport
        self.safeArea = safeArea
        frame = fit()
    }
}

extension FieldMonitorLayout {
    // Leave room for the widest 48-point rocker and an 8-point gap on either side.
    var teleprompterDriveDock: MonitorRect? {
        let space = aspectToggle.x - assists.maxX
        let height = min(280, viewport.height * 0.55)
        guard portrait, space >= 64, assists.maxY - height >= status.maxY + 8 else { return nil }
        return MonitorRect(
            x: assists.maxX + (space - 48) / 2, y: assists.maxY - height, width: 48, height: height)
    }
}

#if os(iOS)
    import MonitorUI
    import OpenCineAppKit
    import SwiftUI

    struct MonitorTeleprompterOverlay: View {
        @Bindable var model: MonitorTeleprompterModel
        let layout: FieldMonitorLayout
        let safeArea: MonitorSafeArea
        let shown: MonitorScopeChrome
        let motionCluster: Bool
        let extraObstacles: @MainActor () -> [MonitorRect]
        let interactive: Bool
        let onSettings: () -> Void
        @Environment(\.monitorTeleprompterObstacles) private var chromeObstacles
        @State private var playbackPlate: TeleprompterPlate?

        var body: some View {
            if let script = model.script {
                let plate = TeleprompterPlate(previous: playbackPlate, playing: model.playing,
                    viewport: layout.viewport, safeArea: safeArea) {
                    TeleprompterOverlayLayout.frame(layout: layout, safeArea: safeArea,
                        shown: shown, motionCluster: motionCluster, extraObstacles: extraObstacles() + chromeObstacles)
                }
                let frame = plate.frame
                if !model.showsPreview {
                    Color.black.frame(width: layout.picture.width, height: layout.picture.height)
                        .position(x: layout.picture.midX, y: layout.picture.midY).allowsHitTesting(
                            false)
                }
                TeleprompterReader(
                    text: script.text, fontSize: model.fontSize, speed: model.speed,
                    mirrored: model.mirrored, backgroundOpacity: model.backgroundOpacity,
                    playing: $model.playing,
                    position: Binding(get: { model.position }, set: { model.position = $0 }),
                    resetID: model.resetID, interactive: interactive,
                    onSpeed: { model.speed = $0 }, onSettings: onSettings
                )
                .frame(width: frame.width, height: frame.height).position(
                    x: frame.midX, y: frame.midY
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("teleprompter.overlay")
                .onChange(of: model.playing ? plate : nil, initial: true) { _, value in playbackPlate = value }
            }
        }
    }

    struct MonitorTeleprompterInspector<Looks: MonitorLookProvider>: View {
        @Bindable var model: MonitorTeleprompterModel
        let assist: MonitorAssistState<Looks>
        let viewport: CGSize
        let safeArea: MonitorSafeArea
        let tools: [MonitorAssistSelection]
        let onDismiss: () -> Void

        private func descriptor(_ tool: MonitorAssistSelection) -> MonitorInspectorTool<
            MonitorAssistSelection
        > {
            MonitorInspectorTool(
                value: tool, title: tool.title, label: tool.rawValue, contentStyle: .fullWidth)
        }
        var body: some View {
            MonitorToolInspector(
                selection: descriptor(.teleprompter),
                tools: tools.filter(\.hasConfiguration).map(descriptor), viewport: viewport,
                safeArea: EdgeInsets(
                    top: safeArea.top, leading: safeArea.leading, bottom: safeArea.bottom,
                    trailing: safeArea.trailing),
                onSelect: { assist.configureTool = $0 }, onDismiss: onDismiss,
                glyph: { selection in
                    if let tool = selection.sharedTool {
                        MonitorAssistToolGlyph(tool: tool, size: 17)
                    }
                },
                content: {
                    VStack(spacing: 12) {
                        MonitorSettingsRowCard {
                            MonitorSettingsInlineRow(title: model.script?.sourceURL?.host ?? model.script?.name
                                ?? MonitorLocalization.text(MonitorTeleprompterCopy.noScript), showTopDivider: false) {
                                MonitorSettingsActionPill(
                                    title: model.script == nil ? MonitorLocalization.text(MonitorTeleprompterCopy.addShort) : MonitorLocalization.text(MonitorTeleprompterCopy.edit),
                                    icon: model.script == nil ? .plus : .pencil
                                ) {
                                    onDismiss()
                                    model.requestEditor()
                                }
                                .accessibilityLabel(MonitorLocalization.text(MonitorTeleprompterCopy.manage))
                                .accessibilityIdentifier("teleprompter.manage")
                            }
                        }
                        MonitorTeleprompterOptions(model: model)
                        MonitorSettingsRowCard {
                            MonitorSettingsSwitchInlineRow(title: MonitorLocalization.text(MonitorTeleprompterCopy.keepInClean),
                                showTopDivider: false, isOn: assist.cleanViewPinnedTools.contains(.teleprompter)) {
                                    assist.toggleCleanViewPin(.teleprompter)
                                }
                        }
                    }
                },
                footer: {
                    EmptyView()
                }
            )
            .onAppear { model.pause() }
        }
    }
#endif
