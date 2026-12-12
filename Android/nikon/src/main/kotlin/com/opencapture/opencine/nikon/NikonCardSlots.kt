package com.opencapture.opencine.nikon

import com.opencapture.opencine.media.StorageReadoutCycle

/**
 * The body's cards and the slot it records video to, for a slot readout and its one-tap switch.
 *
 * `MovieRecordDestination` (0xD0A3, UINT8) names the video slot: 1 for slot 1, 2 for slot 2. If the
 * chosen slot is empty the body records to the other card, and it refuses the write while it
 * records (Nikon MTP spec, ZR and Z9). No property says CFexpress or SD, so the readout names slots
 * only. Swift twin: `NikonCardSlots`; both read `Fixtures/nikon-card-slots.tsv`.
 */
public data class NikonCardSlots(
    /** Inserted cards, by slot. */
    val cards: List<Card>,
    /** The slot the body records video to; null when it has not said. */
    val activeSlot: Int?,
) {
    /** One inserted card: its physical slot and free space. */
    public data class Card(val slot: Int, val freeBytes: Long?)

    /** One card as the readout shows it: free space in the shared storage form ("905GB"). */
    public data class Entry(val slot: Int, val free: String, val isActive: Boolean)

    /** The cards in slot order, the active one marked. */
    val entries: List<Entry>
        get() = cards.sortedBy { it.slot }.map {
            Entry(it.slot, StorageReadoutCycle.freeSpace(it.freeBytes), it.slot == activeSlot)
        }

    /** The card the body records video to, when it is inserted. */
    val activeCard: Card?
        get() = cards.firstOrNull { it.slot == activeSlot }

    /**
     * The slot a tap writes: the other slot, only with cards in both slots, a known active slot, the
     * body in standby and a settable property. The readback, not the tap, moves the readout.
     */
    public fun switchTarget(recording: Boolean, settable: Boolean): Int? {
        val active = activeSlot ?: return null
        if (recording || !settable || active !in 1..2) return null
        if (!cards.map { it.slot }.containsAll(listOf(1, 2))) return null
        return 3 - active
    }

    public companion object {
        /** The slot a raw `MovieRecordDestination` value names; null outside 1 and 2. */
        public fun movieRecordSlot(raw: Int): Int? = raw.takeIf { it == 1 || it == 2 }

        /** The control label for a slot ("Slot 1"). */
        public fun label(slot: Int): String = "Slot $slot"

        /** The raw `MovieRecordDestination` value a control label writes; null for anything else. */
        public fun movieRecordSlot(label: String): Int? {
            val words = label.trim().lowercase().split(' ')
            if (words.size != 2 || words[0] != "slot") return null
            return words[1].toIntOrNull()?.takeIf { it == 1 || it == 2 }
        }
    }
}
