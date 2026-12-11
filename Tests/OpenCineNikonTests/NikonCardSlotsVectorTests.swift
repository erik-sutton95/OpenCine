import Foundation
import Testing

@testable import OpenCineNikon

/// The Swift half of `Fixtures/nikon-card-slots.tsv`; Kotlin reads the same rows.
@Suite struct NikonCardSlotsVectorTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineNikonTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/nikon-card-slots.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    @Test func rawValuesNameSlotsOneAndTwo() throws {
        let rows = Self.rows.filter { $0[0] == "raw" }
        #expect(rows.count >= 4)
        for row in rows {
            let slot = NikonCardSlots.movieRecordSlot(raw: try #require(UInt8(row[1])))
            #expect((slot.map(String.init) ?? "-") == row[2], "\(row)")
        }
    }

    @Test func labelsWriteTheirSlot() {
        let rows = Self.rows.filter { $0[0] == "label" }
        #expect(rows.count >= 4)
        for row in rows {
            let raw = NikonCardSlots.movieRecordSlot(label: row[1])
            #expect((raw.map { String($0) } ?? "-") == row[2], "\(row)")
        }
        #expect(NikonCardSlots.label(slot: 2) == "Slot 2")
    }

    @Test func cardsShowFreeSpaceAndTheSwitchIsGated() throws {
        let rows = Self.rows.filter { $0[0] == "slots" }
        #expect(rows.count >= 6)
        for row in rows {
            let cards: [NikonCardSlots.Card] =
                row[1] == "-" ? [] : try row[1].split(separator: ",").map { pair in
                    let parts = pair.split(separator: ":")
                    return NikonCardSlots.Card(
                        slot: try #require(Int(parts[0])), freeBytes: UInt64(parts[1]))
                }
            let slots = NikonCardSlots(cards: cards, activeSlot: Int(row[2]))
            let shown = slots.entries.map { "\($0.slot)\($0.isActive ? "*" : ""):\($0.free)" }
            #expect((shown.isEmpty ? "-" : shown.joined(separator: " ")) == row[5], "\(row)")
            let target = slots.switchTarget(recording: row[3] == "1", settable: row[4] == "1")
            #expect((target.map(String.init) ?? "-") == row[6], "\(row)")
        }
    }
}
