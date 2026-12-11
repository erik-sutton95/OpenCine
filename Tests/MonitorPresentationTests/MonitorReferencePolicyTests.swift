import Foundation
import MonitorPresentation
import Testing

/// Issue #466: what a tap on REF does, and the A/B blink's timing. Kotlin mirror:
/// `MonitorReferencePolicyTest`.
struct MonitorReferencePolicyTests {
    @Test func aFirstTapCapturesThenTapsShowOrHideAndAMismatchOpensOptions() {
        func tap(_ reference: Bool, _ compatible: Bool, _ capture: Bool, _ saving: Bool = false)
            -> MonitorReferenceTapAction
        {
            .resolve(hasReference: reference, compatible: compatible, canCapture: capture, saving: saving)
        }
        #expect(tap(false, false, true) == .capture)
        #expect(tap(false, false, false) == .options)
        #expect(tap(false, false, true, true) == .options)
        #expect(tap(true, true, true) == .toggle)
        #expect(tap(true, false, true) == .options)
        #expect(tap(true, true, false) == .options)
    }

    @Test func blinkIntervalStaysInTenthsFromATenthToTenSeconds() {
        #expect(MonitorReferenceBlink.range == 0.1...10)
        #expect(MonitorReferenceBlink.standard == 1.0)
        #expect(MonitorReferenceBlink.clamped(0.04) == 0.1)
        #expect(MonitorReferenceBlink.clamped(2.46) == 2.5)
        #expect(MonitorReferenceBlink.clamped(12) == 10)
        #expect(MonitorReferenceBlink.clamped(.nan) == 1.0)
        #expect(MonitorReferenceBlink.tenths(1.0) == 10 && MonitorReferenceBlink.seconds(tenths: 25) == 2.5)
        #expect(MonitorReferenceBlink.seconds(tenths: 0) == 0.1 && MonitorReferenceBlink.seconds(tenths: 400) == 10)
    }

    @Test func blinkShowsTheReferenceFirstThenTheLivePictureEachForOneInterval() {
        let shown = [0, 0.45, 0.55, 1.05, 1.49, 1.51].map {
            MonitorReferenceBlink.showsReference(elapsed: $0, interval: 0.5)
        }
        #expect(shown == [true, true, false, true, true, false])
        #expect(MonitorReferenceBlink.showsReference(elapsed: 2.5, interval: 1.0))
        #expect(!MonitorReferenceBlink.showsReference(elapsed: 1.5, interval: 1.0))
        #expect(MonitorReferenceBlink.showsReference(elapsed: -1, interval: 1.0))
        #expect(MonitorReferenceBlink.showsReference(elapsed: .nan, interval: 1.0))
    }
}
