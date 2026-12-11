package com.opencapture.opencine.appkit

import com.opencapture.monitorui.CamerasPageStatus
import com.opencapture.opencine.core.RouteKind

/**
 * What the phone itself sees of its links to cameras, for the one line on the cameras page
 * (Swift `PhoneLinks`, OpenCine #477): a camera on the cable, its Wi-Fi or hotspot, cellular only,
 * Local Network off.
 *
 * Values only. Each app reads its own platform and fills what it can see without asking for a
 * permission; what it cannot see keeps its default and the line leaves it out (the Wi-Fi name only
 * where the OS gives it to the app).
 */
public data class PhoneLinks(
    /** Cameras the phone sees on its cable without asking for access. */
    public val usbCameras: Int = 0,
    public val wiFi: WiFi = WiFi.Off,
    /** This phone's own hotspot is on (iOS sees it once a device has joined). */
    public val hotspotOn: Boolean = false,
    /** A cellular data link is up. */
    public val cellular: Boolean = false,
    /** The app's Local Network access is off (iOS). */
    public val localNetworkOff: Boolean = false,
) {
    /** Wi-Fi as the phone sees it. */
    public sealed interface WiFi {
        /** Not on a Wi-Fi network (the radio is off, or nothing joined). */
        public data object Off : WiFi

        /** On a Wi-Fi network; its [name] when the platform lets the app read it. */
        public data class Joined(public val name: String?) : WiFi
    }

    /**
     * The line: the cable, then the network, then Local Network, joined with " · ". It needs
     * attention when Local Network is off, or when the phone has no Wi-Fi or hotspot and no camera
     * on its cable, so a wireless camera cannot be reached from here.
     */
    public val status: CamerasPageStatus
        get() {
            val parts = mutableListOf<String>()
            if (usbCameras == 1) parts += "USB camera attached" else if (usbCameras > 1) parts += "$usbCameras USB cameras attached"
            (wiFi as? WiFi.Joined)?.let { joined ->
                val named = joined.name?.trim().orEmpty()
                parts += if (named.isEmpty()) "On Wi-Fi" else "Wi-Fi “$named”"
            }
            if (hotspotOn) parts += "Hotspot on"
            val offline = wiFi == WiFi.Off && !hotspotOn
            if (offline) parts += if (cellular) "Cellular only" else "No Wi-Fi"
            if (localNetworkOff) parts += "Local Network off"
            return CamerasPageStatus(parts.joinToString(" · "), attention = localNetworkOff || (offline && usbCameras == 0))
        }
}

/** What the phone sees on its cable before any access prompt (Swift `CableSight`). */
public enum class CableSight {
    /** A camera is on the cable (Android lists a USB device without asking). */
    CAMERA,

    /** Nothing is on the cable. */
    NOTHING,

    /**
     * The platform cannot tell before a prompt. iOS: ImageCaptureCore lists a camera only after
     * the app has asked for camera control access.
     */
    UNKNOWN,
}

/**
 * Badges on the routes a setup guide offers, and the route it opens on (Swift `RouteBadges`,
 * OpenCine #477). Badges are naming only: USB-C is the best link; the phone's hotspot is the
 * suggested wireless one when the phone sees no cable. A camera on the cable opens the guide on
 * USB-C; otherwise the guide keeps its own default (the camera's Wi-Fi, which needs no setup on the
 * camera).
 */
public object RouteBadges {
    public fun badge(kind: RouteKind, cable: CableSight): String? = when (kind) {
        RouteKind.USB -> "Best"
        RouteKind.PHONE_HOTSPOT -> if (cable == CableSight.NOTHING) "Suggested" else null
        RouteKind.CAMERA_ACCESS_POINT, RouteKind.INFRASTRUCTURE_NETWORK, RouteKind.CAPTURE_DEVICE -> null
    }

    /** The route a guide opens on: USB-C when a camera is on the cable and the guide offers it. */
    public fun preselected(kinds: List<RouteKind>, cable: CableSight): RouteKind? =
        if (cable == CableSight.CAMERA && RouteKind.USB in kinds) RouteKind.USB else null
}
