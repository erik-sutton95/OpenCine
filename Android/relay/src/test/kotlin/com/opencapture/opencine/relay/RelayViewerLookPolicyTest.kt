package com.opencapture.opencine.relay

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class RelayViewerLookPolicyTest {
    @Test fun followHostIsTheDefaultAndStoredValuesAreStable() {
        assertEquals(RelayViewerLookChoice.FOLLOW_HOST, RelayViewerLookChoice.DEFAULT)
        assertEquals(RelayViewerLookChoice.FOLLOW_HOST, RelayViewerLookChoice.fromStored(null))
        assertEquals(RelayViewerLookChoice.FOLLOW_HOST, RelayViewerLookChoice.fromStored("sepia"))
        assertEquals(listOf("followHost", "off", "own"), RelayViewerLookChoice.entries.map { it.storedValue })
        assertEquals(RelayViewerLookChoice.OWN, RelayViewerLookChoice.fromStored("own"))
    }

    @Test fun availabilityFollowsTheHostRevisionAndTheLookItSent() {
        fun availability(revision: Int?, has: Boolean = false, usable: Boolean = true) =
            RelayViewerLookPolicy.availability(revision, 1, has, usable)
        assertEquals(RelayHostLookAvailability.PENDING, availability(null))
        assertEquals(RelayHostLookAvailability.UNSUPPORTED, availability(0))
        assertEquals(RelayHostLookAvailability.UNSUPPORTED, availability(0, has = true))
        assertEquals(RelayHostLookAvailability.PENDING, availability(1))
        assertEquals(RelayHostLookAvailability.RECEIVED, availability(2, has = true))
        assertEquals(RelayHostLookAvailability.UNUSABLE, availability(1, has = true, usable = false))
    }

    @Test fun followHostKeepsThisDevicesLookUntilTheHostsArrivesAndOverridesWin() {
        fun decide(choice: RelayViewerLookChoice, host: RelayHostLookAvailability) =
            RelayViewerLookPolicy.decide(choice, host)
        val follow = RelayViewerLookChoice.FOLLOW_HOST
        assertEquals(RelayViewerLookDecision(RelayViewerLookSource.HOST, false), decide(follow, RelayHostLookAvailability.RECEIVED))
        assertEquals(RelayViewerLookDecision(RelayViewerLookSource.OWN, false), decide(follow, RelayHostLookAvailability.PENDING))
        assertEquals(RelayViewerLookDecision(RelayViewerLookSource.OWN, true), decide(follow, RelayHostLookAvailability.UNSUPPORTED))
        assertEquals(RelayViewerLookDecision(RelayViewerLookSource.OWN, true), decide(follow, RelayHostLookAvailability.UNUSABLE))
        for (host in RelayHostLookAvailability.entries) {
            assertEquals(RelayViewerLookDecision(RelayViewerLookSource.NONE, false), decide(RelayViewerLookChoice.OFF, host))
            assertEquals(RelayViewerLookDecision(RelayViewerLookSource.OWN, false), decide(RelayViewerLookChoice.OWN, host))
        }
    }

    @Test fun revisionZeroIsNeverDeclaredAndOnlyListedNonCoreKindsAreExtensions() {
        val shared = RelayWireProfile.SHARED_MONITOR
        assertEquals(0, shared.revision)
        assertNull(shared.declaredRevision)
        val revised = RelayWireProfile("_revised._tcp", 2, servedCameraTXTKey = "ch", watchableTXTKey = "w",
            messageKinds = RelayWireProfile.CORE_MESSAGE_KINDS + 0x06, revision = 1)
        assertEquals(1, revised.declaredRevision)
        assertTrue(revised.isExtensionKind(0x06))
        assertFalse(revised.isExtensionKind(0x02))
        assertFalse(revised.isExtensionKind(0x07))
        assertFalse(shared.isExtensionKind(0x06))
        assertEquals(0, RelayPeerHello(2, "Old").declaredRevision)
        assertEquals(1, RelayPeerHello(2, "New", revision = 1).declaredRevision)
    }
}
