package com.opencapture.opencine.appkit

import com.opencapture.opencine.core.CameraSessionID
import com.opencapture.opencine.core.ControlEpoch

/**
 * What the member is lending at handoff. Its control link can change later while the same
 * camera stays on screen. Commands still require the current link's own admission.
 */
internal data class LiveViewEndpoint(
    val slot: Int,
    val cameraID: String,
    /** A copy for value comparison even when the member's identity bytes change in place. */
    val provenIdentity: List<Byte>?,
    val controlHost: String,
    val session: CameraSessionID,
    val epoch: ControlEpoch,
)

/**
 * One borrow of a camera for presentation. Reopening the same source creates a distinct lease.
 * Only the lender knows how to take it back. A lease never closes a camera link or grants
 * command authority across a repair. Main-thread confined like the shell and stage.
 */
internal class SessionLease<Source>(val source: Source, release: (SessionLease<Source>) -> Unit) {
    private var returnToOwner: ((SessionLease<Source>) -> Unit)? = release
    val isReleased: Boolean get() = returnToOwner == null

    /** Consume the callback before calling out, including a reentrant dismissal. */
    fun release() {
        val action = returnToOwner
        returnToOwner = null
        action?.invoke(this)
    }
}
