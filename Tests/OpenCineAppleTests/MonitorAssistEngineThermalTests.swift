import Foundation
import Testing

@testable import OpenCineApple

/// #474: scopes and analysis shed load first; Low Power Mode counts as a hot device for them only.
/// The live picture has no thermal gate. Kotlin twin: `ScopeSamplingTest.lowPowerShedsScopesAsSerious`.
@Suite struct MonitorAssistEngineThermalTests {
    @Test func lowPowerModeShedsScopesAsTheSeriousTier() {
        #expect(MonitorAssistEngine.thermalMultiplier(.nominal, lowPowerMode: false) == 1)
        #expect(MonitorAssistEngine.thermalMultiplier(.fair, lowPowerMode: true)
            == MonitorAssistEngine.thermalMultiplier(.serious, lowPowerMode: false))
        #expect(MonitorAssistEngine.thermalMultiplier(.critical, lowPowerMode: true)
            == MonitorAssistEngine.thermalMultiplier(.critical, lowPowerMode: false),
            "Low Power never eases a hotter tier")
        #expect(MonitorAssistEngine.minInterval(activeScopeCount: 1, thermalState: .nominal, lowPowerMode: true)
            == MonitorAssistEngine.minInterval(activeScopeCount: 1, thermalState: .serious, lowPowerMode: false))
    }
}
