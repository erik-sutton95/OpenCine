import Foundation
import MonitorPresentation
import Testing

/// The Swift half of `Fixtures/reference-copy.tsv`. Compose keeps the twin `MonitorReferenceCopy`
/// in `Android/monitor-ui` and reads the same rows (`MonitorReferenceCopyVectorTest`), so the
/// Reference tool reads the same on both platforms.
@Suite struct MonitorReferenceCopyVectorTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // MonitorPresentationTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/reference-copy.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    static let constants: [String: String] = [
        "title": MonitorReferenceCopy.title,
        "chipLabel": MonitorReferenceCopy.chipLabel,
        "savedReference": MonitorReferenceCopy.savedReference,
        "noReference": MonitorReferenceCopy.noReference,
        "noReferenceHint": MonitorReferenceCopy.noReferenceHint,
        "saveLiveFrame": MonitorReferenceCopy.saveLiveFrame,
        "replaceReference": MonitorReferenceCopy.replaceReference,
        "showReference": MonitorReferenceCopy.showReference,
        "mode": MonitorReferenceCopy.mode,
        "blend": MonitorReferenceCopy.blend,
        "split": MonitorReferenceCopy.split,
        "blink": MonitorReferenceCopy.blink,
        "blinkInterval": MonitorReferenceCopy.blinkInterval,
        "side": MonitorReferenceCopy.side,
        "left": MonitorReferenceCopy.left,
        "right": MonitorReferenceCopy.right,
        "opacity": MonitorReferenceCopy.opacity,
        "framingDiffers": MonitorReferenceCopy.framingDiffers,
        "waitingForPicture": MonitorReferenceCopy.waitingForPicture,
        "replaceTitle": MonitorReferenceCopy.replaceTitle,
        "replaceConfirm": MonitorReferenceCopy.replaceConfirm,
        "cancel": MonitorReferenceCopy.cancel,
        "unavailableTitle": MonitorReferenceCopy.unavailableTitle,
        "unavailableLive": MonitorReferenceCopy.unavailableLive,
        "unavailablePlayback": MonitorReferenceCopy.unavailablePlayback,
        "ok": MonitorReferenceCopy.ok,
        "saving": MonitorReferenceCopy.saving,
        "saved": MonitorReferenceCopy.saved,
        "empty": MonitorReferenceCopy.empty,
        "divider": MonitorReferenceCopy.divider,
    ]

    static func rows(_ kind: String) -> [[String]] { rows.filter { $0.first == kind } }

    @Test func everyConstantReadsTheSharedText() {
        let fixture = Self.rows("text")
        #expect(
            Set(fixture.map { $0[1] }) == Set(Self.constants.keys),
            "fixture missing or a constant unshared")
        #expect(fixture.count == Self.constants.count, "a key appears twice")
        for row in fixture { #expect(Self.constants[row[1]] == row[2], "\(row)") }
    }

    @Test func derivedLabelsReadTheSharedText() throws {
        let divider = Self.rows("divider")
        #expect(!divider.isEmpty)
        for row in divider {
            let fraction = try #require(Double(row[1]))
            #expect(MonitorReferenceCopy.dividerValue(fraction) == row[2], "\(row)")
        }
        let interval = Self.rows("interval")
        #expect(!interval.isEmpty)
        for row in interval {
            let seconds = try #require(Double(row[1]))
            #expect(MonitorReferenceCopy.intervalValue(seconds) == row[2], "\(row)")
        }
        let state = Self.rows("state")
        #expect(state.count == 3)
        for row in state {
            #expect(
                MonitorReferenceCopy.state(saving: row[1] == "1", hasReference: row[2] == "1")
                    == row[3], "\(row)")
        }
    }
}
