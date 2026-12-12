#if os(iOS)
import MonitorUI
import OpenCineAppKit
import SwiftUI

/// The Display tab's readouts and layout card: the camera values size (the record
/// button keeps its size), a switch for each readout tile the app's sources report in video and
/// in photo, and Reset On-Screen Tool Positions. Kotlin twin: `SettingsInterfaceLayout`.
struct MonitorSettingsInterfaceLayoutCard: View {
    let model: MonitorInterfaceLayoutModel?
    let resetPositions: (() -> Void)?
    let feedback: () -> Void
    private typealias Copy = MonitorInterfaceLayoutCopy
    @State private var positionsReset = false

    var body: some View {
        MonitorSettingsRowCard(title: Copy.title) {
            if let model {
                MonitorSettingsInlineRow(title: Copy.size, help: Copy.sizeHelp, showTopDivider: false) {
                    sizeStepper(model)
                }
                tiles(model, Copy.videoTiles, model.videoTiles, photo: false)
                tiles(model, Copy.photoTiles, model.photoTiles, photo: true)
            }
            if let resetPositions {
                MonitorSettingsInlineRow(title: Copy.resetPositions, help: Copy.resetPositionsHelp,
                    showTopDivider: model != nil, stacked: true) {
                    MonitorSettingsActionPill(title: localized("Reset")) {
                        feedback(); resetPositions(); positionsReset = true
                    }
                    .accessibilityLabel(Copy.resetPositions)
                    .accessibilityIdentifier("monitor.settings.interface.resetPositions")
                }
                if positionsReset {
                    Text(Copy.positionsReset).font(MonitorTheme.font(11)).foregroundStyle(MonitorTheme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
                        .accessibilityIdentifier("monitor.settings.interface.positionsReset")
                }
            }
        }
    }

    private func sizeStepper(_ model: MonitorInterfaceLayoutModel) -> some View {
        HStack(spacing: 6) {
            stepButton("minus", Copy.smaller, enabled: model.canShrink) { model.stepSize(by: -1) }
            MonitorSettingsValueText(value: Copy.sizeLabel(model.sizePercent))
                .frame(minWidth: 48)
            stepButton("plus", Copy.larger, enabled: model.canGrow) { model.stepSize(by: 1) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Copy.size)
        .accessibilityValue(Copy.sizeLabel(model.sizePercent))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.stepSize(by: 1)
            case .decrement: model.stepSize(by: -1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("monitor.settings.interface.size")
    }

    private func stepButton(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void)
        -> some View
    {
        Button { feedback(); action() } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .bold))
                .frame(width: 36, height: 32)
                .foregroundStyle(enabled ? MonitorTheme.accent : MonitorTheme.muted)
                .background(MonitorTheme.accent.opacity(enabled ? 0.16 : 0.06), in: Capsule())
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).accessibilityLabel(label)
    }

    @ViewBuilder
    private func tiles(_ model: MonitorInterfaceLayoutModel, _ title: String, _ tiles: [MonitorReadoutTile],
        photo: Bool) -> some View
    {
        if !tiles.isEmpty {
            Text(title.uppercased()).font(MonitorTheme.font(10.5, weight: .bold)).kerning(0.6)
                .foregroundStyle(MonitorTheme.muted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 14).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(tiles.enumerated()), id: \.element) { index, tile in
                MonitorSettingsSwitchInlineRow(title: tile.title, help: tile.help ?? (index == 0 ? Copy.tilesHelp : nil),
                    isOn: model.isShown(tile, photo: photo),
                    identifier: "monitor.settings.interface.\(photo ? "photo" : "video").\(tile.rawValue)",
                    feedback: feedback) { model.toggle(tile, photo: photo) }
            }
        }
    }
}
#endif
