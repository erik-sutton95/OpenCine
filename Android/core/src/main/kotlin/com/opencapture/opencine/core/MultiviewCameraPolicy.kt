package com.opencapture.opencine.core

/**
 * What one camera needs from a shared network, as a line of the network setup's checklist. The
 * integration supplies it, only for a camera whose Wi-Fi limits are known. Swift twin:
 * `CameraNetworkNote`.
 */
public data class CameraNetworkNote(public val title: String, public val detail: String)

/**
 * What a Multiview stage may do with one integration's cameras: whether a camera may join a stage,
 * whether the stage shows its picture, and whether the coordinator may find a member by probing
 * hosts. Every integration supplies one, with or without a [StationCommissioner], so an
 * integration whose cameras join a network only from their own menus still answers. Swift twin:
 * `MultiviewCameraPolicy`.
 */
public class MultiviewCameraPolicy<Camera>(
    /**
     * Whether the coordinator may find a member's address by probing hosts on the shared network
     * ([MultiviewMemberLink.probe]). False for cameras that must never be dialled unasked: the
     * integration then finds members from its own sightings.
     */
    public val discoversByProbe: Boolean = true,
    hostKey: ((address: String) -> String)? = null,
    qualification: (camera: Camera, experimental: Boolean) -> MulticamQualification,
    hasPreview: (camera: Camera) -> Boolean,
    /**
     * Whether discovery saw this camera now, for an integration whose Add list also offers cameras
     * it only remembers (saved setups); null when every listed camera was seen.
     */
    seenNearby: ((camera: Camera) -> Boolean)? = null,
    /** What this camera needs from a shared network, null when it is not known to be limited. */
    networkNote: ((camera: Camera) -> CameraNetworkNote?)? = null,
) {
    private val qualify = qualification
    private val preview = hasPreview
    private val key = hostKey
    private val seen = seenNearby
    private val note = networkNote

    /** Whether this camera, in this configuration, may join a stage. */
    public fun qualification(camera: Camera, experimental: Boolean): MulticamQualification = qualify(camera, experimental)

    /** Whether a stage shows this camera's picture; without it only the network join is checked. */
    public fun hasPreview(camera: Camera): Boolean = preview(camera)

    /**
     * Whether discovery saw this listed camera now (not only a saved setup that may be off):
     * Reconnect last cameras opens only these.
     */
    public fun seenNearby(camera: Camera): Boolean = seen?.invoke(camera) ?: true

    /**
     * What this camera needs from a shared network, for the setup's checklist; null when the
     * integration knows no limit.
     */
    public fun networkNote(camera: Camera): CameraNetworkNote? = note?.invoke(camera)

    /**
     * The form two addresses of this integration's cameras compare in (an integration that
     * normalizes hosts supplies its rule); the address itself by default. The coordinator compares
     * reserved, excluded and controlled hosts by this key.
     */
    public fun hostKey(address: String): String = key?.invoke(address) ?: address

    /** Integrations add their own policy as an extension property on this companion. */
    public companion object
}
