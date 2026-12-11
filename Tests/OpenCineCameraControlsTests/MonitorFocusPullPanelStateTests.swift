import Testing

@testable import OpenCineCameraControls

/// The focus pull panel offers Run only with marks, no running pull and an AF mode to pull with,
/// and freezes the marks while a pull runs. Kotlin twin: `MonitorFocusPullPanelStateTest`.
@Suite struct MonitorFocusPullPanelStateTests {
    private func state(marks: Int, running: Bool = false, unavailable: String? = nil) -> MonitorFocusPullPanelState {
        MonitorFocusPullPanelState(
            modes: ["PULL", "SEQ"], mode: 1,
            marks: (0..<marks).map { .init(id: $0, hold: "2 s") },
            holds: ["0.5 s", "1 s", "2 s"], newHold: "2 s", addingPoints: false, running: running,
            status: "", unavailable: unavailable, capacity: 6)
    }

    @Test func runNeedsMarksAnIdlePullAndAnAFMode() {
        #expect(!state(marks: 0).canRun)
        #expect(state(marks: 2).canRun)
        #expect(!state(marks: 2, running: true).canRun)
        #expect(!state(marks: 2, unavailable: "MF").canRun)
    }

    @Test func marksAreEditableOnlyWhileIdle() {
        #expect(state(marks: 1).editable)
        #expect(!state(marks: 1, running: true).editable)
    }
}
