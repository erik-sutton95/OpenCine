import Foundation
import OpenCineMedia

/// The body's cards and the slot it records video to, for a slot readout and its one-tap switch.
///
/// `MovieRecordDestination` (0xD0A3, UINT8) names the video slot: 1 for slot 1, 2 for slot 2. If the
/// chosen slot is empty the body records to the other card, and it refuses the write while it
/// records (Nikon MTP spec, ZR and Z9). No property or StorageInfo field says CFexpress or SD, so
/// the readout names slots only. Each card shows its free space in the shared storage form. Kotlin
/// twin: `NikonCardSlots`; both read `Fixtures/nikon-card-slots.tsv`.
public struct NikonCardSlots: Equatable, Sendable {
    /// One inserted card: its physical slot and free space.
    public struct Card: Equatable, Sendable {
        public let slot: Int
        public let freeBytes: UInt64?

        public init(slot: Int, freeBytes: UInt64?) {
            self.slot = slot
            self.freeBytes = freeBytes
        }
    }

    /// One card as the readout shows it.
    public struct Entry: Equatable, Sendable {
        public let slot: Int
        /// Free space in the shared storage form ("905GB").
        public let free: String
        /// Whether the body records video to this card.
        public let isActive: Bool
    }

    /// Inserted cards, by slot.
    public let cards: [Card]
    /// The slot the body records video to; nil when it has not said.
    public let activeSlot: Int?

    public init(cards: [Card], activeSlot: Int?) {
        self.cards = cards.sorted { $0.slot < $1.slot }
        self.activeSlot = activeSlot
    }

    /// The cards in slot order, the active one marked.
    public var entries: [Entry] {
        cards.map {
            Entry(
                slot: $0.slot, free: StorageReadoutCycle.freeSpace(bytes: $0.freeBytes),
                isActive: $0.slot == activeSlot)
        }
    }

    /// The card the body records video to, when it is inserted.
    public var activeCard: Card? { cards.first { $0.slot == activeSlot } }

    /// The slot a tap writes: the other slot, only with cards in both slots, a known active slot,
    /// the body in standby and a settable property. The readback, not the tap, moves the readout.
    public func switchTarget(recording: Bool, settable: Bool) -> Int? {
        guard !recording, settable, let activeSlot, [1, 2].contains(activeSlot),
            Set(cards.map(\.slot)).isSuperset(of: [1, 2])
        else { return nil }
        return 3 - activeSlot
    }

    /// The slot a raw `MovieRecordDestination` value names; nil outside 1 and 2.
    public static func movieRecordSlot(raw: UInt8) -> Int? {
        raw == 1 || raw == 2 ? Int(raw) : nil
    }

    /// The control label for a slot ("Slot 1").
    public static func label(slot: Int) -> String { "Slot \(slot)" }

    /// The raw `MovieRecordDestination` value a control label writes; nil for anything else.
    public static func movieRecordSlot(label: String) -> UInt8? {
        let words = label.trimmingCharacters(in: .whitespaces).lowercased().split(separator: " ")
        guard words.count == 2, words[0] == "slot", let slot = UInt8(words[1]), slot == 1 || slot == 2
        else { return nil }
        return slot
    }
}
