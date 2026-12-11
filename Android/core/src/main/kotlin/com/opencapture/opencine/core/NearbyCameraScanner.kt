package com.opencapture.opencine.core

/**
 * Finds cameras near the phone (over Bluetooth) for a Multiview stage's Add list and network scan.
 * The coordinator decides when a scan is needed and stops it when nothing consumes it. An
 * integration or the app supplies it. Swift twin: `NearbyCameraScanner`.
 */
public interface NearbyCameraScanner<Camera> {
    /** Waits until the radio can scan; false when it never will (Bluetooth off or refused). */
    public suspend fun waitUntilReady(): Boolean

    /** Reports cameras as they are seen, repeats included, until [stop] or cancellation. */
    public suspend fun scan(found: (Camera) -> Unit)

    /** Stops the radio scan. */
    public fun stop()

    /**
     * How long a camera stays listed without being reported again, in milliseconds: a scanner that
     * repeats its sightings every pass names a few passes, and a camera it stops seeing leaves the
     * Add list. Null (the default) keeps every camera listed until the scan restarts.
     */
    public val sightingLifetimeMillis: Long?
        get() = null
}
