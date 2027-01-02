package com.opencapture.opencine.dji

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** A local write receipt, valid only for the endpoint that wrote it. */
class LiveViewDispatch internal constructor(val sentAt: Long, private val current: () -> Boolean) {
    val isCurrent: Boolean get() = current()
}

internal fun writeLiveEnable(
    current: () -> Boolean,
    arm: () -> Unit,
    write: () -> Boolean,
    now: () -> Long,
): LiveViewDispatch? {
    if (!current()) return null
    arm()
    if (!current() || !write() || !current()) return null
    return LiveViewDispatch(now(), current)
}

/** A binding belongs to one installation of a camera Network, even during the loss grace. */
internal class DatalinkNetworkBinding(private val current: () -> Long?) {
    @Volatile private var generation: Long? = null
    val isCurrent: Boolean get() = generation?.let { it == current() } == true

    fun bind(expected: Long) {
        if (expected != current()) throw DatalinkHandshakeException("camera network changed")
        generation = expected
    }

    fun clear() { generation = null }
}

/** The main-thread repair owner must drain before the newest Wi-Fi replacement can run. */
internal class PendingReassociation(private val scope: CoroutineScope) {
    private var pending: Job? = null

    fun request(current: () -> Boolean, busy: () -> Boolean, liveOnNewNetwork: () -> Boolean, repair: () -> Unit) {
        cancel()
        pending = scope.launch {
            if (MediaLiveResumeRunner.awaitRepairSlot(current, busy) && !liveOnNewNetwork()) repair()
        }
    }

    fun cancel() {
        pending?.cancel()
        pending = null
    }
}
