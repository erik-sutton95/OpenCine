package com.opencapture.opencine.appkit

import com.opencapture.monitorui.CamerasPageStatus
import com.opencapture.opencine.core.IntegrationID
import com.opencapture.opencine.core.RouteKind
import com.opencapture.opencine.core.SavedCamera
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** SIMULATED links (Swift `PhoneLinksTests`): the line names what the phone sees (OpenCine #477). */
class PhoneLinksTest {
    @Test fun aCameraOnTheCableAndTheWiFiNameLeadTheLine() {
        val status = PhoneLinks(usbCameras = 1, wiFi = PhoneLinks.WiFi.Joined("Set-5G"), cellular = true).status
        assertEquals("USB camera attached · Wi-Fi “Set-5G”", status.text)
        assertFalse(status.attention)
    }

    @Test fun severalCamerasOnCablesAreCounted() {
        val status = PhoneLinks(usbCameras = 2, wiFi = PhoneLinks.WiFi.Joined(null)).status
        assertEquals("2 USB cameras attached · On Wi-Fi", status.text)
    }

    @Test fun aNetworkWithoutAReadableNameIsJustWiFi() {
        assertEquals("On Wi-Fi", PhoneLinks(wiFi = PhoneLinks.WiFi.Joined(null)).status.text)
        assertEquals("On Wi-Fi", PhoneLinks(wiFi = PhoneLinks.WiFi.Joined(" ")).status.text)
    }

    @Test fun cellularOnlyNeedsAttention() {
        val status = PhoneLinks(cellular = true).status
        assertEquals("Cellular only", status.text)
        assertTrue(status.attention)
    }

    @Test fun theHotspotIsALinkOfItsOwn() {
        val status = PhoneLinks(hotspotOn = true, cellular = true).status
        assertEquals("Hotspot on", status.text)
        assertFalse(status.attention)
    }

    @Test fun noLinkAtAllSaysNoWiFi() {
        assertEquals(CamerasPageStatus("No Wi-Fi", attention = true), PhoneLinks().status)
    }

    @Test fun aCameraOnTheCableNeedsNoWiFi() {
        assertEquals(CamerasPageStatus("USB camera attached · No Wi-Fi", attention = false), PhoneLinks(usbCameras = 1).status)
    }

    @Test fun localNetworkOffComesLastAndNeedsAttention() {
        val status = PhoneLinks(wiFi = PhoneLinks.WiFi.Joined("Set"), localNetworkOff = true).status
        assertEquals("Wi-Fi “Set” · Local Network off", status.text)
        assertTrue(status.attention)
    }

    @Test fun theSpokenLineSaysWhoseLinksTheseAre() {
        val status = PhoneLinks(usbCameras = 1, wiFi = PhoneLinks.WiFi.Joined("Set")).status
        assertEquals("This phone: USB camera attached, Wi-Fi “Set”", status.spoken)
    }
}

/** SIMULATED routes (Swift `RouteBadgesTests`): badges from what the phone sees before a prompt. */
class RouteBadgesTest {
    private val camera = SavedCamera(id = "one", integration = IntegrationID("test.station"), advertisedName = "Body A", model = "Model 1")

    @Test fun usbIsBestWhateverTheCableShows() {
        for (cable in CableSight.entries) assertEquals("Best", RouteBadges.badge(RouteKind.USB, cable))
    }

    @Test fun theHotspotIsSuggestedOnlyWhenThePhoneSeesNoCable() {
        assertEquals("Suggested", RouteBadges.badge(RouteKind.PHONE_HOTSPOT, CableSight.NOTHING))
        assertNull(RouteBadges.badge(RouteKind.PHONE_HOTSPOT, CableSight.CAMERA))
        assertNull(RouteBadges.badge(RouteKind.PHONE_HOTSPOT, CableSight.UNKNOWN))
    }

    @Test fun otherRoutesCarryNoBadge() {
        for (kind in listOf(RouteKind.CAMERA_ACCESS_POINT, RouteKind.INFRASTRUCTURE_NETWORK, RouteKind.CAPTURE_DEVICE)) {
            for (cable in CableSight.entries) assertNull(RouteBadges.badge(kind, cable))
        }
    }

    @Test fun aCameraOnTheCableOpensTheGuideOnUsb() {
        val kinds = listOf(RouteKind.CAMERA_ACCESS_POINT, RouteKind.PHONE_HOTSPOT, RouteKind.USB)
        assertEquals(RouteKind.USB, RouteBadges.preselected(kinds, CableSight.CAMERA))
        assertNull(RouteBadges.preselected(kinds, CableSight.NOTHING))
        assertNull(RouteBadges.preselected(kinds, CableSight.UNKNOWN))
        assertNull(RouteBadges.preselected(listOf(RouteKind.CAMERA_ACCESS_POINT), CableSight.CAMERA))
    }

    @Test fun theSharedChooserCarriesTheBadges() {
        val routes = listOf(
            StationSetupRoute(RouteKind.USB), StationSetupRoute(RouteKind.PHONE_HOTSPOT),
            StationSetupRoute(RouteKind.CAMERA_ACCESS_POINT),
        )
        val seen = stationSetupChooser(camera, routes, cable = CableSight.NOTHING)
        assertEquals(listOf(RouteKind.PHONE_HOTSPOT, RouteKind.CAMERA_ACCESS_POINT, RouteKind.USB), seen.options.map { it.kind })
        assertEquals(listOf("Suggested", null, "Best"), seen.options.map { it.badge })
        assertEquals(listOf(null, null, "Best"), stationSetupChooser(camera, routes).options.map { it.badge })
    }
}
