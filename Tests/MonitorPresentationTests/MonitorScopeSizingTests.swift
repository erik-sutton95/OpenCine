import MonitorPresentation
import Testing

struct MonitorScopeSizingTests {
    @Test func freshScopesMatchEachDeviceCanvas() {
        #expect(MonitorScopeSizing.scale(portrait: true, tablet: false) == 0.6)
        #expect(MonitorScopeSizing.scale(portrait: false, tablet: false) == 0.8)
        #expect(MonitorScopeSizing.scale(portrait: true, tablet: true) == 0.8)
        #expect(MonitorScopeSizing.scale(portrait: false, tablet: true) == 1)
    }

    @Test func manualSizeIsPreservedAcrossRotationAndDeviceClass() {
        for portrait in [false, true] {
            for tablet in [false, true] {
                #expect(
                    MonitorScopeSizing.scale(portrait: portrait, tablet: tablet, preferred: 1.2)
                        == 1.2)
                #expect(
                    MonitorScopeSizing.scale(portrait: portrait, tablet: tablet, preferred: 1) == 1)
            }
        }
    }

    @Test func invalidPreferencesCannotProduceUnboundedGeometry() {
        #expect(MonitorScopeSizing.scale(portrait: true, tablet: false, preferred: .nan) == 0.6)
        #expect(MonitorScopeSizing.scale(portrait: true, tablet: false, preferred: 100) == 1.6)
        #expect(MonitorScopeSizing.scale(portrait: false, tablet: true, preferred: -1) == 0.6)
    }

    /// #469 pinch. Kotlin mirror: MonitorScopePanelPlacementTest `pinchScalesFromTheStartSizeWithinTheCornerRange`.
    @Test func pinchScalesFromTheStartSizeWithinTheCornerRange() {
        #expect(MonitorScopeSizing.pinched(from: 1, magnification: 1.25) == 1.25)
        #expect(abs(MonitorScopeSizing.pinched(from: 0.8, magnification: 0.9) - 0.72) < 1e-12)
        #expect(MonitorScopeSizing.pinched(from: 1.2, magnification: 4) == 1.6)
        #expect(MonitorScopeSizing.pinched(from: 0.8, magnification: 0.1) == 0.6)
        #expect(MonitorScopeSizing.pinched(from: 1.1, magnification: .nan) == 1.1)
        #expect(MonitorScopeSizing.pinched(from: 1.1, magnification: 0) == 1.1)
        #expect(MonitorScopeSizing.range == 0.6...1.6)
    }
}
