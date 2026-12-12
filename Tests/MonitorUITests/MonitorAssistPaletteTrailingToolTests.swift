#if os(iOS)
import MonitorPresentation
import SwiftUI
import Testing

@testable import MonitorUI

@MainActor
struct MonitorAssistPaletteTrailingToolTests {
    @Test(arguments: [false, true])
    func activeTrailingToolStaysVisibleWithoutChangingFavorites(portrait: Bool) {
        let off = palette(portrait: portrait, armed: false)
        let armed = palette(portrait: portrait, armed: true)
        let favorites = ["falseColor", "lut"]
        #expect(off.orderedTools(frozen: false, pinned: []).map(\.id) == favorites)
        let compact = armed.orderedTools(frozen: false, pinned: []).map(\.id)
        #expect(compact == (portrait ? ["voiceControl"] : ["falseColor", "voiceControl"]))
        for menu in [off, armed] {
            #expect(menu.orderedTools(frozen: true, pinned: ["lut", "falseColor"]).map(\.id) ==
                ["lut", "falseColor", "voiceControl"])
        }
    }

    private func palette(portrait: Bool, armed: Bool) -> MonitorAssistPalette<EmptyView> {
        MonitorAssistPalette(
            tools: [
                .init(id: "lut", title: "LUT", enabled: false, hasOptions: true),
                .init(id: "falseColor", title: "FALSE", enabled: true, hasOptions: true),
            ],
            layout: .init(portrait: portrait, tablet: false, expanded: true, toolCount: 3,
                maximumWidth: 400, maximumHeight: 200),
            trailingTool: .init(id: "voiceControl", title: "VOICE", enabled: armed, hasOptions: true),
            usageSeed: ["falseColor": 10, "voiceControl": 100],
            usage: .constant(MonitorToolUsage()), expanded: .constant(false),
            onToggle: { _ in }, onOptions: { _ in }, icon: { _ in EmptyView() })
    }
}
#endif
