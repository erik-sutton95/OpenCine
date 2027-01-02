package com.opencapture.opencine.dji

/** Read and updated under the transport monitor. An opening window and the
 * associated ACK cursors are evidence from the very same telemetry packet. */
internal class DatalinkHandshakeAdmission {
    data class Evidence(val acknowledged: Boolean, val windowKnown: Boolean)

    data class Windows(val video: Int, val reliable: Int, val extra: Int)

    private var epoch = 0L
    private var acknowledged = false
    private var window: Int? = null
    private var video: Int? = null
    private var reliable: Int? = null
    private var telemetry: Windows? = null

    fun reset(epoch: Long) {
        if (epoch < this.epoch) return
        this.epoch = epoch
        acknowledged = false
        window = null
        video = null
        reliable = null
        telemetry = null
    }

    fun receive(bytes: ByteArray, epoch: Long) {
        if (epoch != this.epoch || bytes.size < 8) return
        when (bytes[6].toInt()) {
            0 -> acknowledged = true
            // A longer status push carries DUML at the window offsets.
            1 -> if (bytes.size == 34) {
                if (window == null) window = (u16(bytes, 8) + 8) and 0xffff
                val sample = Windows(u16(bytes, 10), u16(bytes, 18), u16(bytes, 26))
                telemetry = sample
                advanceReliable(sample.reliable)
            }
            // Android observes video before the local impairment gate.
            2 -> video = u16(bytes, 4)
            3 -> advanceReliable(u16(bytes, 4))
        }
    }

    private fun advanceReliable(candidate: Int) {
        val previous = reliable
        if (previous == null || isForwardReliableCursor(previous, candidate)) reliable = candidate
    }

    fun windows(): Windows? {
        if (!acknowledged) return null
        val sample = telemetry ?: return null
        return Windows(video ?: sample.video, reliable ?: sample.reliable, sample.extra)
    }

    fun initialCommandSequence(): Int? = if (acknowledged) window else null

    fun evidence(): Evidence = Evidence(acknowledged, window != null)

    private fun u16(bytes: ByteArray, offset: Int): Int =
        (bytes[offset].toInt() and 0xff) or ((bytes[offset + 1].toInt() and 0xff) shl 8)
}

internal fun isForwardReliableCursor(current: Int, candidate: Int): Boolean {
    val delta = (candidate - current) and 0xFFFF
    return delta != 0 && delta < 0x8000
}
