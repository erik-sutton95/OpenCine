package com.opencapture.opencine.appkit

import com.opencapture.opencine.core.StationNetwork
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class StationNetworkCredentialsTest {
    @Test fun openWifiIsAllowedButHotspotRequiresAPassphrase() {
        assertTrue(validStationCredentials("Test network", "", false))
        assertFalse(validStationCredentials("Test hotspot", "", true))
        assertFalse(validStationCredentials("Test network", "short", false))
        assertTrue(validStationCredentials("Test hotspot", "test-passphrase", true))
    }

    @Test fun namesAndPasswordsRespectWireByteBounds() {
        assertFalse(validStationCredentials("", "test-passphrase", false))
        assertTrue(validStationCredentials("é".repeat(16), "a".repeat(63), false))
        assertFalse(validStationCredentials("é".repeat(17), "test-passphrase", false))
        assertFalse(validStationCredentials("Test network", "é".repeat(32), false))
    }

    // A Wi-Fi password: required for a network this phone knows is secured, optional when the
    // security is unknown or open (a refused join then asks to check it). Swift twin:
    // StationNetworkSetupRulesTests.

    @Test fun aSecuredNetworkNeedsItsPasswordBeforeConnect() {
        assertFalse(validStationCredentials("Studio", "", false, secured = true))
        assertTrue(validStationCredentials("Studio", "synthetic1", false, secured = true))
        kotlin.test.assertEquals("This network is secured. Enter its password.", stationPasswordNote("", secured = true))
    }

    @Test fun anEmptyPasswordIsAllowedWhenTheSecurityIsUnknownOrOpen() {
        assertTrue(validStationCredentials("Studio", "", false, secured = null))
        assertTrue(validStationCredentials("Studio", "", false, secured = false))
        kotlin.test.assertEquals("Leave it empty only for an open network.", stationPasswordNote("", secured = null))
        kotlin.test.assertNull(stationPasswordNote("", secured = false))
    }

    @Test fun aPhoneOnSixGigahertzWarnsBeforeCamerasJoin() {
        for (lower in listOf(null, 2_437, 5_180, 5_885)) kotlin.test.assertNull(stationBandNote(lower))
        for (six in listOf(5_955, 7_115)) assertTrue(stationBandNote(six)!!.contains("6 GHz"))
    }

    @Test fun aSetupSavedWithAPasswordMarksItsNetworkSecured() {
        val saved = listOf(StationNetwork("Studio", "synthetic1", false))
        kotlin.test.assertEquals(true, stationNetworkSecurity("Studio", saved, current = null))
        kotlin.test.assertEquals(false, stationNetworkSecurity("Venue", saved, current = false))
        kotlin.test.assertNull(stationNetworkSecurity("Venue", saved, current = null))
    }
}

